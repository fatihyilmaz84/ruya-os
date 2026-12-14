#pragma once

#include "PlatformBackend.h"

#include <QHash>
#include <QVariantList>

// In-memory Platform1.Manage as the service serves it: the service's families (lifecycle allowed
// while unset, the ROM access families asking, roms.manage allowed while unset and admin only), choices allowed, denied or
// cleared per profile. Answers asynchronously, like D-Bus. It accepts exactly the keys the
// service's table does (the exact keys, `rom.` plus a lowercase SHA-1, `roms.` plus a system id),
// and leaves the admin rule to Platform::mayChange. The manager door: requests open until they are
// answered or closed (ListAccessRequests lists them), answers recorded in order.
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

    // Tests only. A manager request of `profile`'s `app` opens and gets its id. With `announce` the
    // shell hears ManageRequested (on the next turn); without, it only waits to be read back by
    // ListAccessRequests, as a request made while the shell was not running.
    QString openManageRequest(const QString &profile, const QString &app, const QString &action,
                              const QVariantMap &args, bool announce);
    // A request of the ROM door (scope "pick"): listed by ListAccessRequests, never announced here
    // (the shell ignores it until the ROM door's picker exists).
    QString openRomRequest(const QString &profile, const QString &app);
    // The request ends without an answer and is no longer listed; with `announce` the shell hears
    // ManageClosed, without it the shell is not told (the service forgot it first).
    void closeManageRequest(const QString &request, bool announce);
    // Every AnswerManage the shell made, in order: {request, status, job, result}.
    QVariantList answers() const { return m_answers; }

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

    QList<CapabilityInfo> m_capabilities;
    QHash<QString, QList<PermissionInfo>> m_permissions; // by profile id
    QList<QVariantMap> m_openRequests; // the records ListAccessRequests lists, oldest first
    QVariantList m_answers;
    int m_requestCount = 0;
    int m_delay = 0;
    int m_pending = 0;
};
