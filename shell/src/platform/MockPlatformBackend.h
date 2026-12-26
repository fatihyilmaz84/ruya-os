#pragma once

#include "PlatformBackend.h"

#include <QHash>
#include <QVariantList>

// In-memory Platform1.Manage as the service serves it: the service's families (lifecycle allowed
// while unset, the ROM access families asking, roms.manage allowed while unset and admin only), choices allowed, denied or
// cleared per profile. Answers asynchronously, like D-Bus. It accepts exactly the keys the
// service's table does (the exact keys, `rom.` plus a lowercase SHA-1, `roms.` plus a system id),
// and leaves the admin rule to Platform::mayChange. The manager door: requests open until they are
// answered or closed (ListAccessRequests lists them), answers recorded in order. The ROM door: its
// requests are open the same way (AnswerAccess).
class MockPlatformBackend final : public PlatformBackend
{
    Q_OBJECT

public:
    explicit MockPlatformBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void listCapabilities() override;
    void listPermissions(const QString &profileId) override;
    void setPermission(const QString &profileId, const QString &appId, const QString &capability,
                       bool allowed) override;
    void clearPermission(const QString &profileId, const QString &appId, const QString &capability) override;
    void listAccessRequests() override;
    void answerManage(const QString &request, const QString &status, const QString &job) override;
    void answerAccess(const QString &request, const QString &choice, const QStringList &ids) override;
    void heldOpen() override;

    // Tests only. A manager request of `profile`'s `app` opens and gets its id. With `announce` the
    // shell hears ManageRequested (on the next turn); without, it only waits to be read back by
    // ListAccessRequests, as a request made while the shell was not running.
    QString openManageRequest(const QString &profile, const QString &app, const QString &action,
                              const QVariantMap &args, bool announce);
    // A ROM door request of `profile`'s `app` (`scope` with its `args`, every key written) opens and
    // gets its id; announced (AccessRequested, on the next turn) or only listed, as a manager
    // request.
    QString openAccessRequest(const QString &profile, const QString &app, const QString &scope,
                              const QVariantMap &args, bool announce);
    // The request (of either door) ends without the shell's answer and is no longer listed; with
    // `announce` the shell hears ManageClosed or AccessClosed with `reason`, without it the shell is
    // not told (the service forgot it first).
    void closeRequest(const QString &request, bool announce, const QString &reason);
    // The active profile is now `active` ("": locked): when it changed, every open request of the
    // profile that left is closed and announced with reason "profile", as the service does at a
    // switch or a lock.
    void followActiveProfile(const QString &active);
    // Every AnswerManage the shell made, in order: {request, status, job, result}.
    QVariantList answers() const { return m_answers; }
    // Every AnswerAccess the shell made, in order: {request, choice, ids, result}.
    QVariantList accessAnswers() const { return m_accessAnswers; }
    // How many requests of both doors are open: what ListAccessRequests would list.
    int openRequestCount() const { return int(m_openRequests.size()); }
    // What HeldOpen lists; `status` other than "ok": the call fails with it.
    void setHeldOpen(const QList<HeldOpenInfo> &held, const QString &status) { m_held = held; m_heldStatus = status; }
    // Every AnswerAccess after this answers `status` ("limit-reached": the answer counted this
    // time only; "too-many-held": nothing was granted; after both the request is over; "failed" or
    // "invalid-argument": it stays open); "" is the service answering normally again.
    void setAccessFault(const QString &status) { m_accessFault = status; }
    // Every SetPermission and ClearPermission after this answers `status` and changes nothing; ""
    // is the service answering normally again.
    void setPermissionFault(const QString &status) { m_permissionFault = status; }

    // Tests only. Replies to the list calls arrive after `ms` (0: next event loop turn), with the
    // data as it was when asked; the number of replies still on their way. Lets a test play an old
    // reply landing after a newer one.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }
    void reset();

private:
    template<typename F> void later(F &&reply);
    int indexOfRequest(const QString &request) const;
    // The status of a change of (profile, app, key) before it is made: "ok" or "invalid-argument".
    QString check(const QString &profileId, const QString &appId, const QString &capability) const;
    // check() and the store's limits for a SetPermission: "ok", "invalid-argument" or "limit-reached".
    QString checkSet(const QString &profileId, const QString &appId, const QString &capability) const;

    QList<CapabilityInfo> m_capabilities;
    QHash<QString, QList<PermissionInfo>> m_permissions; // by profile id
    QList<QVariantMap> m_openRequests; // the records ListAccessRequests lists, oldest first
    QVariantList m_answers;
    QVariantList m_accessAnswers;
    QList<HeldOpenInfo> m_held;
    QString m_heldStatus = QStringLiteral("ok");
    QString m_accessFault;
    QString m_permissionFault;
    QString m_active; // the active profile as followActiveProfile last heard it (not reset: it is Profiles')
    int m_requestCount = 0;
    int m_delay = 0;
    int m_pending = 0;
};
