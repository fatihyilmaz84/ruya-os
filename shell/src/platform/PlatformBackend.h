#pragma once

#include "RequestSequence.h"

#include <QList>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <optional>

// One capability family of org.ruyaos.Platform1 (ListCapabilities, a(ssb)): its key as the service
// writes it ("lifecycle", or a form such as "rom.<sha1>"), what it is while unset ("allow" or
// "ask") and whether only an admin changes it (always one exact key, so it is matched by equality:
// the shell parses no key).
struct CapabilityInfo
{
    QString key;
    QString defaultState;
    bool adminOnly = false;
};

// One choice the player made (ListPermissions): `capability` of `appId` is allowed (true) or denied
// (false). A key that is not listed is unset: its family's default.
struct PermissionInfo
{
    QString appId;
    QString capability;
    bool allowed = false;
};

// One manager door request the shell has to execute (ManageRequested; a ManageRequest record of
// ListAccessRequests): `action` is one of Platform1.xml's ManageRequested ("delete", "start-import", "play",
// "choose-default-app", "move", "add-location", "remove-location") and
// `args` holds the action's arguments with every key written ("ids" as a QStringList for
// "delete"; "filter", a map with ListEntries' keys, for "move").
struct ManageRequestInfo
{
    QString request;
    QString profile;
    QString app;
    QString action;
    QVariantMap args;

    // A record of ListAccessRequests as a manager request, or none for a ROM door request
    // (AccessRequestInfo::fromRecord takes those: the key `action` tells the two apart).
    static std::optional<ManageRequestInfo> fromRecord(const QVariantMap &record)
    {
        const QString action = record.value(QStringLiteral("action")).toString();
        if (action.isEmpty())
            return std::nullopt;
        return ManageRequestInfo{record.value(QStringLiteral("request")).toString(),
                                 record.value(QStringLiteral("profile")).toString(),
                                 record.value(QStringLiteral("app")).toString(), action,
                                 record.value(QStringLiteral("args")).toMap()};
    }
};

// One ROM door request the player has to answer (AccessRequested; a Request record of
// ListAccessRequests): `scope` is "pick", "hash", "system" or "all", and `args` holds the scope's
// arguments with every key written (`system` s, `several` b, `sha1s` as a QStringList).
struct AccessRequestInfo
{
    QString request;
    QString profile;
    QString app;
    QString scope;
    QVariantMap args;

    // A record of ListAccessRequests as a ROM door request, or none for a manager request (it
    // has `action`: ManageRequestInfo::fromRecord takes it) and for a record of neither kind.
    static std::optional<AccessRequestInfo> fromRecord(const QVariantMap &record)
    {
        const QString scope = record.value(QStringLiteral("scope")).toString();
        if (scope.isEmpty() || record.contains(QStringLiteral("action")))
            return std::nullopt;
        return AccessRequestInfo{record.value(QStringLiteral("request")).toString(),
                                 record.value(QStringLiteral("profile")).toString(),
                                 record.value(QStringLiteral("app")).toString(), scope,
                                 record.value(QStringLiteral("args")).toMap()};
    }
};

// What one running app instance was handed by OpenRom (Manage.HeldOpen).
struct HeldOpenInfo
{
    QString profile;
    QString app;
    QString instance;
    QStringList ids;
};

// Whether the service takes `status` with `job` as the answer to a request `action` (AnswerManage; ManageResponse in
// Platform1.xml says which words each request ends with): a job of at most 64 bytes with every "ok" of a start-import, with one of a
// move or an add-location when a job was started, and never else.
inline bool manageAnswerFits(const QString &action, const QString &status, const QString &job)
{
    static const QStringList common{QStringLiteral("ok"), QStringLiteral("cancelled"), QStringLiteral("not-allowed"),
                                    QStringLiteral("busy"), QStringLiteral("failed")};
    const auto is = [&action](const char *name) { return action == QLatin1String(name); };
    const bool ok = status == QLatin1String("ok");
    if (job.toUtf8().size() > 64 || (!job.isEmpty() && !(ok && (is("start-import") || is("move") || is("add-location")))))
        return false;
    if (ok && is("start-import") && job.isEmpty())
        return false;
    if (status == QLatin1String("invalid-argument") || status == QLatin1String("not-found"))
        return !is("add-location");
    if (status == QLatin1String("unavailable"))
        return is("play") || is("delete") || is("move");
    if (status == QLatin1String("no-app"))
        return is("play");
    if (status == QLatin1String("read-only"))
        return is("move");
    return common.contains(status);
}

// The arguments of Manage.AnswerAccess as QtDBus marshals them: request s, choice s, ids `as` (a
// QStringList; a QML array is a QVariantList, which QtDBus would send as `av`, so the caller
// converts it first). No QtDBus here, so the types are checked on every host (tst_main.cpp,
// checkAccessAnswerArguments).
inline QVariantList accessAnswerArguments(const QString &request, const QString &choice, const QStringList &ids)
{
    return {request, choice, QVariant::fromValue(ids)};
}

// Transport behind the Platform QML singleton: org.ruyaos.Platform1.Manage over D-Bus
// (api/dbus/org.ruyaos.Platform1.xml), or an in-memory mock. Results arrive asynchronously through
// signals, so QML code behaves the same with either. Status strings: see the XML.
class PlatformBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    virtual void listCapabilities() = 0;
    virtual void listPermissions(const QString &profileId) = 0;
    virtual void setPermission(const QString &profileId, const QString &appId, const QString &capability,
                               bool allowed) = 0;
    // Makes the choice unset again (Manage.ClearPermission).
    virtual void clearPermission(const QString &profileId, const QString &appId, const QString &capability) = 0;
    // The requests still open at both ROM doors, oldest first (ListAccessRequests): what a
    // restarted shell asks for.
    virtual void listAccessRequests() = 0;
    // The shell's answer to an open manager request (AnswerManage); `job` is "" (an import's job id
    // joins with the import sheet).
    virtual void answerManage(const QString &request, const QString &status, const QString &job) = 0;
    // The shell's answer to an open ROM door request (AnswerAccess): `choice` is "always", "once",
    // "deny" or "cancel"; `ids` the entries picked or confirmed (empty for system, all, deny and
    // cancel).
    virtual void answerAccess(const QString &request, const QString &choice, const QStringList &ids) = 0;

    // What each running instance was handed by OpenRom (HeldOpen).
    virtual void heldOpen() = 0;

    // The backend signals Manage's closing signals are connected to, exactly their D-Bus arguments
    // (request s, reason s): QtDBus delivers a signal only to a slot whose parameters it can fill,
    // so DBusPlatformBackend connects through these and tst_main.cpp checks them on every host.
    static const char *manageClosedSignal() { return SIGNAL(manageClosed(QString, QString)); }
    static const char *accessClosedSignal() { return SIGNAL(accessClosed(QString, QString)); }

signals:
    void capabilitiesListed(const QString &status, const QList<CapabilityInfo> &capabilities);
    void permissionsListed(const QString &profileId, const QString &status, const QList<PermissionInfo> &permissions);
    void permissionSet(const QString &profileId, const QString &appId, const QString &capability,
                       const QString &status);
    void permissionCleared(const QString &profileId, const QString &appId, const QString &capability,
                           const QString &status);
    // A manager request was made (ManageRequested), or ended other than by the shell's own answer
    // (ManageClosed; `reason` "root", "ended", "profile", "denied" or "timeout").
    void manageRequested(const ManageRequestInfo &request);
    void manageClosed(const QString &request, const QString &reason);
    // A ROM door request was made (AccessRequested), or a request the shell was shown ended other
    // than by its own answer (AccessClosed; `reason` "root", "app", "ended", "profile", "timeout").
    void accessRequested(const AccessRequestInfo &request);
    void accessClosed(const QString &request, const QString &reason);
    // AnswerAccess's result for `request`: "ok", "invalid-argument" (the service does not know the
    // request, or it does not wait for the player, or the ids do not fit: it stays open if it
    // knows it), "not-allowed", "limit-reached" (the store's cap: an "always" was granted only this
    // time), "too-many-held" (the instance's cap of ROMs: nothing granted) or "failed" (GameData1
    // did not answer: the request stays open).
    void accessAnswered(const QString &request, const QString &result);
    // ListAccessRequests: the records of both ROM doors, oldest first (each request type's
    // fromRecord takes its own).
    void accessRequestsListed(const QString &status, const QList<QVariantMap> &records);
    // AnswerManage's result for `request`: "ok", "invalid-argument" (the service does not know the
    // request, or the status), "not-allowed" or "failed".
    void manageAnswered(const QString &request, const QString &result);
    // HeldOpen; `held` is empty unless "ok".
    void heldOpenListed(const QString &status, const QList<HeldOpenInfo> &held);

protected:
    // Replies can arrive out of order: number each list request when it is sent and report only
    // the newest outcome so far (RequestSequence.h; a failure counts). The permission list is one
    // sequence for every profile: the pane shows one profile at a time, so asking for another
    // profile's list makes the older reply stale.
    quint64 beginCapabilitiesRequest() { return m_capabilitiesSeq.begin(); }
    void deliverCapabilities(quint64 request, const QString &status, const QList<CapabilityInfo> &capabilities)
    {
        if (m_capabilitiesSeq.accept(request))
            emit capabilitiesListed(status, capabilities);
    }
    quint64 beginPermissionsRequest() { return m_permissionsSeq.begin(); }
    void deliverPermissions(quint64 request, const QString &profileId, const QString &status,
                            const QList<PermissionInfo> &permissions)
    {
        if (m_permissionsSeq.accept(request))
            emit permissionsListed(profileId, status, permissions);
    }
    quint64 beginHeldOpenRequest() { return m_heldOpenSeq.begin(); }
    void deliverHeldOpen(quint64 request, const QString &status, const QList<HeldOpenInfo> &held)
    {
        if (m_heldOpenSeq.acceptLatest(request))
            emit heldOpenListed(status, held);
    }

private:
    RequestSequence m_heldOpenSeq;
    RequestSequence m_capabilitiesSeq;
    RequestSequence m_permissionsSeq;
};
