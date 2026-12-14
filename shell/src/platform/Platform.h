#pragma once

#include "PlatformBackend.h"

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
// Manager requests (ADR-048 A12.4, A12.9): an app of the manager door asks the shell to delete
// entries of the ROM collection. The facade queues what the service announces (ManageRequested; read
// back with ListAccessRequests when the shell starts and when a profile signs in), oldest first,
// and holds the first as `manageRequest`. A request that cannot be shown is answered at once: of a
// profile that is not the active admin "not-allowed", an action the shell cannot execute yet
// (start-import) "failed", ids that make no request "invalid-argument". The card calls
// confirmManage() (the delete through GameData, then the answer) or cancelManage().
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
    // The manager request to show: { request, profile, app, action, args, ids, count, seq }, `ids`
    // the entry ids once each and `count` how many; empty while none waits. A request
    // whose profile may no longer manage (another profile signed in) is answered "not-allowed" at
    // once, so the card never shows it; confirmManage() asks mayManage() again as well.
    Q_PROPERTY(QVariantMap manageRequest READ manageRequest NOTIFY manageRequestChanged)
    // How many requests wait behind `manageRequest`.
    Q_PROPERTY(int manageWaiting READ manageWaiting NOTIFY manageRequestChanged)
    // True from confirmManage() until its delete has returned: Confirm and Cancel do nothing then.
    Q_PROPERTY(bool manageBusy READ isManageBusy NOTIFY manageBusyChanged)

public:
    explicit Platform(std::unique_ptr<PlatformBackend> backend, QObject *parent = nullptr);
    ~Platform() override;

    static Platform *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList capabilities() const { return m_capabilities; }
    QVariantList permissions() const { return m_permissions; }
    QString permissionsProfile() const { return m_permissionsProfile; }
    bool isMock() const { return m_backend->isMock(); }
    QVariantMap manageRequest() const;
    int manageWaiting() const { return qMax(0, int(m_manageQueue.size()) - 1); }
    bool isManageBusy() const { return !m_busyRequest.isEmpty(); }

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
    // Asks the service for the open manager requests (a request outlives the shell). Done once
    // the facade exists and whenever a profile signs in; nothing is asked while nobody is signed in.
    Q_INVOKABLE void refreshManageRequests();
    // The player confirmed the current request: checks mayManage again ("not-allowed" if it fails),
    // deletes through GameData and answers the app with the outcome ("ok", or GameData's "busy",
    // "invalid-argument", "failed"). The next request becomes current when the answer is in.
    Q_INVOKABLE void confirmManage();
    // The player declined (Back or Cancel): the app is answered "cancelled".
    Q_INVOKABLE void cancelManage();

    // Tests only, and only with the mock backend (otherwise no-ops).
    Q_INVOKABLE void mockReset();
    // A manager request of `profile`'s `app` (action "delete" with args {ids}); returns its id. With
    // `announce` the service tells the shell (ManageRequested); without, it only waits to be read
    // back (refreshManageRequests), as a request made while the shell was not running.
    Q_INVOKABLE QString mockManageRequest(const QString &profile, const QString &app, const QString &action,
                                          const QVariantMap &args, bool announce = true);
    // Asks for the open requests; the reply arrives after `ms` and shows them as they are now.
    Q_INVOKABLE void mockRefreshManageDelayed(int ms);
    // A request of the ROM door (it is listed with the manager's; the shell ignores it here).
    Q_INVOKABLE QString mockRomRequest(const QString &profile, const QString &app);
    // The request ends without an answer; with `announce` the service tells the shell
    // (ManageClosed), without it the shell finds out only when its answer is refused.
    Q_INVOKABLE void mockCloseManage(const QString &request, bool announce = true);
    // The answers the shell sent, in order: { request, status, job, result }.
    Q_INVOKABLE QVariantList mockManageAnswers() const;
    // Asks for `profileId`'s list; the reply arrives after `ms` and shows the data as it is now.
    Q_INVOKABLE void mockRefreshDelayed(int ms, const QString &profileId);
    Q_INVOKABLE int mockPendingReplies() const;

signals:
    // The queue of manager requests changed (a request came, was answered or closed).
    void manageRequestChanged();
    void manageBusyChanged();
    // `request` was answered `status`; `result` is the service's reply ("ok", "invalid-argument":
    // it no longer knew the request, ...). The request is gone from the queue either way.
    void manageAnswered(const QString &request, const QString &status, const QString &result);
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

    void takeManageRequest(const ManageRequestInfo &info);
    void closeManage(const QString &request);
    void onActiveProfileChanged();
    void answerManage(const QString &request, const QString &status);
    void manageReplied(const QString &request, const QString &result);
    void deleteReplied(quint64 call, const QString &status);
    int indexOfManage(const QString &request) const;
    void rememberHandled(const QString &request);
    GameData *gameData() const;

    std::unique_ptr<PlatformBackend> m_backend;
    QList<ManageEntry> m_manageQueue;   // oldest first; the first is `manageRequest`
    QStringList m_handled;              // the requests answered or closed, newest last (answered once)
    QHash<QString, QString> m_answered; // the status of each answer whose reply has not come
    QString m_busyRequest;              // the request whose delete is running
    quint64 m_deleteCall = 0;
    quint64 m_manageSeq = 0;
    QPointer<QQmlEngine> m_engine; // where the Profiles singleton is found (set by create())
    QVariantList m_capabilities;
    QVariantList m_permissions;
    QString m_permissionsProfile;
};
