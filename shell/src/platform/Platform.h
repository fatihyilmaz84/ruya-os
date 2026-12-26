#pragma once

#include "PlatformBackend.h"
#include "RequestBook.h"

#include <QHash>
#include <QList>
#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

#include <memory>

class GameData;

// QML face of org.ruyaos.Platform1.Manage (ADR-022, ADR-048 A3): which capability families exist,
// and what each profile allowed or denied each app (a key not listed is unset: its family's
// default). Backend: RUYA_SERVICES picks it (ServicesChoice.h).
// Who may change whose permissions is decided here, in mayChange() (03 §4.4); the service checks
// the two rules it can tell itself as well (an admin-only key needs an admin signed in, a
// temporary guest keeps nothing).
//
// Manager requests (ADR-048 A12.4, A12.6, A12.9): an app of the manager door asks the shell to delete
// entries of the ROM collection (`delete`, the confirm card), to open its import sheet
// (`start-import`, RUY-1740) or to let the player choose a system's default app
// (`choose-default-app`, the Play with picker; A17.5, RUY-1818), or to move games between the console and its drives (`move`),
// use a drive for games (`add-location`) or stop using one (`remove-location`; A42.1, RUY-2290). The facade queues what the service announces (ManageRequested; read
// back with ListAccessRequests when the shell starts and when a profile signs in), oldest first, as
// `manageRequests`. A request of a profile that is not the active one is
// neither queued nor answered: the service ends it (a switch or a lock closes the profile's
// requests, ManageClosed "profile"; RUY-1720). Another request that cannot be shown is answered at
// once: a delete, a move, an add-location or a remove-location of a profile that is no admin "not-allowed", a start-import of a guest
// or of a choose-default-app "not-allowed" (mayImport's rule), a start-import to a location other than "internal" "not-found" (v1
// copies to "internal" only, RUY-1420), an action the shell cannot execute "failed", ids that make
// no request "invalid-argument". The delete card calls confirmManage(request) (the delete through
// GameData, then the answer) or cancelManage(request); the import sheet runs the import itself
// (ImportSession) and answers with answerImport(request, status, job); the picker's card stores the
// choice through Library and answers with answerDefaultApp(request, status); the card of the three about drives makes its
// calls through GameData and answers with answerDrive(request, status, job).
//
// Both doors' queues are lists, not a head (RUY-1770): the card host picks which request to show
// (RomDoorHost: the front app's oldest, else the oldest), and every answer names its request, so
// an answer never goes to whichever request happens to be first. A request the host holds (its app
// is not in front) keeps its place and the service's 600 s; nothing here answers it.
//
// A manager's Play (ADR-048 A12.1 point 2, RUY-1416) has no card and no admin rule: the facade
// hands the active profile's request to the Shell (playRequested), which starts the game through
// its own launch path and answers it once with answerPlay(); an id that is no string or empty is
// "invalid-argument" at once. A play the service closed, or of a profile that left the active seat,
// is no longer open (playOpen) and is not answered.
//
// ROM access requests (ADR-048 A11.3): an app asks for ROMs (pick, hash, system, all). The facade
// queues AccessRequested the same way (one read-back, `accessRequests` oldest first) and the card or
// picker calls answerAccess(request, choice, ids). A request of a profile that is not the active
// one is neither queued nor answered, when it arrives, when it is read back and at a switch (a
// security filter is not the card's job; the service ends it, AccessClosed "profile"), so the
// shell never counts a refusal for the player. The entries a card shows come from GameData.
class Platform : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // Every capability family, as the last ListCapabilities said: {key, defaultState ("allow" or
    // "ask"), adminOnly}.
    Q_PROPERTY(QVariantList capabilities READ capabilities NOTIFY capabilitiesChanged)
    // The choices of `permissionsProfile`, as the last ListPermissions said: {appId, capability,
    // allowed}. A pair that is not listed is unset: its family's defaultState.
    Q_PROPERTY(QVariantList permissions READ permissions NOTIFY permissionsChanged)
    Q_PROPERTY(QString permissionsProfile READ permissionsProfile NOTIFY permissionsChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)
    // The manager requests waiting for the player, oldest first: { request, profile, app, action,
    // args, ids, count, seq, answering }, `ids` the entry ids once each (a delete; none for the
    // others), `count` how many, and
    // `answering` true from the answer's send until the service's reply removes it (the card hides
    // then). Empty while none waits. A request whose profile left the active seat leaves the list
    // unanswered at the switch (the service closes it), so the card never shows it;
    // confirmManage() asks mayManage() again as well.
    Q_PROPERTY(QVariantList manageRequests READ manageRequests NOTIFY manageRequestChanged)
    // True from confirmManage() until its delete has returned: Confirm and Cancel do nothing then.
    Q_PROPERTY(bool manageBusy READ isManageBusy NOTIFY manageBusyChanged)
    // The ROM requests waiting for the player, oldest first: { request, profile, app, scope, args,
    // system, several, sha1s, seq, answering }: `args` as the service sent it, and `system` (s),
    // `several` (b, "pick") and `sha1s` (the distinct values, "hash") read from it, "" / false / []
    // when the scope has none; `answering` true from the answer's send until the service's reply
    // (false again after a "failed" reply: the request stays open). Each request's profile is the
    // active one (the others never get here), and its scope is one the shell knows.
    Q_PROPERTY(QVariantList accessRequests READ accessRequests NOTIFY accessRequestChanged)

public:
    explicit Platform(std::unique_ptr<PlatformBackend> backend, QObject *parent = nullptr);
    ~Platform() override;

    static Platform *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList capabilities() const { return m_capabilities; }
    QVariantList permissions() const { return m_permissions; }
    QString permissionsProfile() const { return m_permissionsProfile; }
    bool isMock() const { return m_backend->isMock(); }
    QVariantList manageRequests() const;
    bool isManageBusy() const { return !m_busyRequest.isEmpty(); }
    QVariantList accessRequests() const;

    // The one rule of who changes what (lead-45, ADR-022): a profile changes its own permissions,
    // an admin any profile's, a guest nobody's and nobody changes a guest's (its choices would die
    // with it: it has the defaults only). With `key`, an admin-only family (ADR-048 A3: the
    // `adminOnly` of `capabilities`, matched by equality) needs an admin signed in as well. A key
    // the last ListCapabilities did not list as admin only follows the rule without it (the
    // service refuses an admin-only key from a non-admin itself). Fails closed: while that list is
    // empty (not loaded yet) the answer is always false, so a pane lists the families first.
    Q_INVOKABLE bool mayChange(const QString &profileId, const QString &key = QString()) const;

    Q_INVOKABLE void refreshCapabilities();
    // The result arrives as `permissions` / `permissionsProfile`, or as permissionsFailed.
    Q_INVOKABLE void refreshPermissions(const QString &profileId);
    // Allows (true) or denies (false). Refused at once with "not-allowed" when the active profile
    // may not change that key of `profileId` (mayChange); the result arrives as
    // setPermissionFinished.
    Q_INVOKABLE void setPermission(const QString &profileId, const QString &appId, const QString &capability,
                                   bool allowed);
    // Makes the choice unset again (its family's default); refused as setPermission is. The result
    // arrives as clearPermissionFinished.
    Q_INVOKABLE void clearPermission(const QString &profileId, const QString &appId, const QString &capability);

    // May the active profile carry out a manager request of `profileId`? Only an admin who is the
    // profile that asked (the role may change within the request's 600 s: the card asks again).
    Q_INVOKABLE bool mayManage(const QString &profileId) const;
    // May the active profile import for `profileId` (a start-import; A12.3 "anyone admitted, no
    // guest")? Only the profile that asked, signed in, and neither a temporary guest nor a guest-role
    // profile. Fails closed as mayManage(). ImportSession.importNow() checks the same owner again.
    Q_INVOKABLE bool mayImport(const QString &profileId) const;
    // Asks the service for the open requests of both doors (a request outlives the shell). Done once
    // the facade exists and whenever a profile signs in; nothing is asked while nobody is signed in.
    Q_INVOKABLE void refreshRequests();
    // The player confirmed the delete `request`: checks mayManage again ("not-allowed" if it fails),
    // deletes through GameData and answers the app with the outcome ("ok", or GameData's "busy",
    // "invalid-argument", "unavailable", "failed"). Does nothing for an id not in `manageRequests`, a request that
    // is no delete, one whose answer is on its way, or while a delete runs.
    Q_INVOKABLE void confirmManage(const QString &request);
    // The import sheet's answer to the start-import `request` (sent once): "ok" with the started
    // job's id, or "cancelled", "busy", "not-found", "not-allowed", "failed" with no job (the
    // service's own fit: a job exactly with "ok"). Returns false and sends nothing for another
    // word, a job that does not fit, a request that is not a queued start-import of the active
    // profile, or one already answered or closed.
    Q_INVOKABLE bool answerImport(const QString &request, const QString &status, const QString &job = QString());
    // The answer to the choose-default-app `request` (sent once): "ok" (the choice is stored),
    // "cancelled" or "failed". Returns false and sends nothing for another word, a request that is
    // not a queued choose-default-app of the active profile, or one already answered or closed.
    Q_INVOKABLE bool answerDefaultApp(const QString &request, const QString &status);
    // The answer to the move, add-location or remove-location `request` (sent once): a status that ManageResponse has for that
    // action, with the job that a move or an add-location started, if any. Returns false and sends nothing for another word or
    // a job that does not fit, a request that is not a queued one of the three of the active profile, or one already
    // answered or closed.
    Q_INVOKABLE bool answerDrive(const QString &request, const QString &status, const QString &job = QString());
    // Which entries the running apps hold open (HeldOpen); answered by heldOpenListed, the newest ask alone.
    Q_INVOKABLE void readHeldOpen();
    // The player declined `request` (Back or Cancel): the app is answered "cancelled". Does nothing
    // as confirmManage() does.
    Q_INVOKABLE void cancelManage(const QString &request);
    // Is the play `request` (playRequested) still the shell's to answer: not answered, not closed by
    // the service, and of the active profile?
    Q_INVOKABLE bool playOpen(const QString &request) const;
    // Answers the play `request` once: "ok" (the shell took the act: the game is starting, or its
    // Play with picker is shown), "not-found" (the Library holds no such game) or "failed". False,
    // and nothing sent, for another word or a request that is not open (playOpen).
    Q_INVOKABLE bool answerPlay(const QString &request, const QString &status);

    // The player answered the ROM request `request`: `choice` is "always", "once", "deny" or
    // "cancel" (another word is refused and logged), `ids` the entries picked or confirmed (empty
    // for system, all, deny and cancel). An id not in `accessRequests` sends nothing. Each request
    // is answered once: a second call, and a call while its answer is on its way, do nothing. The
    // result arrives as accessAnswered.
    Q_INVOKABLE void answerAccess(const QString &request, const QString &choice, const QStringList &ids = {});

    // Tests only, and only with the mock backend (otherwise no-ops).
    Q_INVOKABLE void mockReset();
    // A manager request of `profile`'s `app` (action "delete" with args {ids}, "play" with {id}, ...);
    // returns its id. With
    // `announce` the service tells the shell (ManageRequested); without, it only waits to be read
    // back (refreshRequests), as a request made while the shell was not running.
    Q_INVOKABLE QString mockManageRequest(const QString &profile, const QString &app, const QString &action,
                                          const QVariantMap &args, bool announce = true);
    // Asks for the open requests; the reply arrives after `ms` and shows them as they are now.
    Q_INVOKABLE void mockRefreshRequestsDelayed(int ms);
    // A ROM door request of `profile`'s `app` (`scope` and its `args`, every key written, as
    // RequestRomAccess takes them); returns its id; `announce` as for mockManageRequest.
    Q_INVOKABLE QString mockAccessRequest(const QString &profile, const QString &app, const QString &scope,
                                          const QVariantMap &args, bool announce = true);
    // The request (of either door) ends without the shell's answer; with `announce` the service
    // tells the shell (ManageClosed or AccessClosed with `reason`: "timeout", or "profile" for the
    // service's own close at a switch or lock), without it the shell finds out only when its answer
    // is refused.
    Q_INVOKABLE void mockCloseRequest(const QString &request, bool announce = true,
                                      const QString &reason = QStringLiteral("timeout"));
    // The answers the shell sent, in order: { request, status, job, result }.
    Q_INVOKABLE QVariantList mockManageAnswers() const;
    // The ROM door answers the shell sent, in order: { request, choice, ids, result }.
    Q_INVOKABLE QVariantList mockAccessAnswers() const;
    // What HeldOpen lists: { profile, app, instance, ids } each; `status` other than "ok": the call fails with it.
    Q_INVOKABLE void mockSetHeldOpen(const QVariantList &held, const QString &status = QStringLiteral("ok"));
    // Every AnswerAccess after this answers `status` ("limit-reached", "too-many-held", "failed",
    // "invalid-argument"); "" ends it.
    Q_INVOKABLE void mockAccessFault(const QString &status);
    // Every SetPermission and ClearPermission after this answers `status` ("failed", "limit-reached", ...)
    // and changes nothing; "" ends it. (The mock also keeps the store's own limits: 256 `rom.<sha1>`
    // keys and 512 keys of an app per profile.)
    Q_INVOKABLE void mockPermissionFault(const QString &status);
    // Asks for `profileId`'s list; the reply arrives after `ms` and shows the data as it is now.
    Q_INVOKABLE void mockRefreshDelayed(int ms, const QString &profileId);
    Q_INVOKABLE int mockPendingReplies() const;
    // The requests of both doors the mock service still holds open.
    Q_INVOKABLE int mockOpenRequests() const;

signals:
    // `manageRequests` changed (a request came, was answered, closed, or its `answering` flipped).
    void manageRequestChanged();
    void manageBusyChanged();
    // `accessRequests` changed (a request came, was answered, closed, or its `answering` flipped).
    void accessRequestChanged();
    // The service replied to the answer of `request` (also to a "cancel" the shell gave on its own):
    // `result` is "ok", "invalid-argument" (it no longer knew the request), "not-allowed",
    // "limit-reached", "too-many-held" or "failed". Except for "failed" the request is gone from the list; after
    // "failed" it is still listed, no longer `answering`, and may be answered again.
    void accessAnswered(const QString &request, const QString &choice, const QString &result);
    // An "always" was granted only this time (the store's caps; AnswerAccess "limit-reached" to an
    // "always"): once per request, for the app that asked. A "limit-reached" to a "deny" is not
    // signalled here, nor is "too-many-held" (the instance's cap of ROMs: the app hears "failed").
    void limitReached(const QString &request, const QString &app);
    // `request` was answered `status`; `result` is the service's reply ("ok", "invalid-argument":
    // it no longer knew the request, ...). The request is gone from the queue either way.
    void manageAnswered(const QString &request, const QString &status, const QString &result);
    // The manager app `app` of the active profile asks to play the entry `id` (the Library item
    // "rom:<id>"): the Shell decides and answers with answerPlay(). Once per request.
    void playRequested(const QString &request, const QString &app, const QString &id);
    // `held`: { profile, app, instance, ids } of each instance that was handed a game; empty unless "ok".
    void heldOpenListed(const QString &status, const QVariantList &held);
    void capabilitiesChanged();
    void permissionsChanged();
    // status: see api/dbus/org.ruyaos.Platform1.xml
    void capabilitiesFailed(const QString &status);
    void permissionsFailed(const QString &profileId, const QString &status);
    // status: as the XML; "not-allowed" also when mayChange said no.
    void setPermissionFinished(const QString &profileId, const QString &appId, const QString &capability,
                               const QString &status);
    void clearPermissionFinished(const QString &profileId, const QString &appId, const QString &capability,
                                 const QString &status);

private:
    // One queued manager request: its arrival number, the record and its distinct entry ids.
    struct ManageEntry
    {
        quint64 seq = 0;
        ManageRequestInfo info;
        QStringList ids;
    };

    // One queued ROM request: its arrival number and the record.
    struct AccessEntry
    {
        quint64 seq = 0;
        AccessRequestInfo info;
    };

    void takeManageRequest(const ManageRequestInfo &info);
    void takePlay(const ManageRequestInfo &info);
    void takeImport(const ManageRequestInfo &info);
    void takeDefaultApp(const ManageRequestInfo &info);
    void takeDrive(const ManageRequestInfo &info);
    // Answers the queued `request` when it is one of `action`, of the active profile, and not
    // answered or closed yet; false, and nothing sent, otherwise.
    bool answerQueued(const QString &request, const QString &action, const QString &status,
                      const QString &job = QString());
    void closeManage(const QString &request);
    void onActiveProfileChanged();
    void onRequestsListed(const QString &status, const QList<QVariantMap> &records);
    void answerManage(const QString &request, const QString &status, const QString &job = QString());
    void manageReplied(const QString &request, const QString &result);
    void deleteReplied(quint64 call, const QString &status);
    void takeAccessRequest(const AccessRequestInfo &info);
    void closeAccess(const QString &request);
    void sendAccessAnswer(const QString &request, const QString &choice, const QStringList &ids);
    void accessReplied(const QString &request, const QString &result);
    QString activeProfile() const;
    // The one profile check of both doors' requests (arrival, read-back, profile switch, a failed
    // answer): is `profile` the active one? A request that is not is never shown and never answered
    // by the shell (the service ends it, RUY-1720).
    bool isOfActiveProfile(const QString &profile) const;
    // Takes the requests of a profile that is not the active one out of `book`'s queue, except those
    // `keep` holds (their answer is on its way). Returns whether it took any.
    template<typename Entry, typename Keep>
    bool dropForeign(RequestBook<Entry> &book, Keep keep);
    GameData *gameData() const;

    std::unique_ptr<PlatformBackend> m_backend;
    RequestBook<ManageEntry> m_manage; // its queue is `manageRequests`
    RequestBook<AccessEntry> m_access; // its queue is `accessRequests`
    // The arrival numbers (`seq`) of both doors' requests: one counter, so the card host compares a
    // manage request with a ROM request and shows the oldest first (RUY-1736). It goes on counting
    // across mockReset().
    quint64 m_seq = 0;
    QString m_busyRequest;            // the request whose delete is running
    QHash<QString, QString> m_plays;  // the plays handed to the Shell and not answered: request -> profile
    quint64 m_deleteCall = 0;
    QPointer<QQmlEngine> m_engine; // where the Profiles singleton is found (set by create())
    QVariantList m_capabilities;
    QVariantList m_permissions;
    QString m_permissionsProfile;
};
