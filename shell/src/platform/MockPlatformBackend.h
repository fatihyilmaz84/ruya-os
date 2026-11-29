#pragma once

#include "PlatformBackend.h"

#include <QHash>

// In-memory Platform1.Manage as the service serves it: the service's families (lifecycle allowed
// while unset, the ROM access families asking, roms.manage allowed while unset and admin only), choices allowed, denied or
// cleared per profile. Answers asynchronously, like D-Bus. It accepts exactly the keys the
// service's table does (the exact keys, `rom.` plus a lowercase SHA-1, `roms.` plus a system id),
// and leaves the admin rule to Platform::mayChange.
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

    // Tests only. Replies to the list calls arrive after `ms` (0: next event loop turn), with the
    // data as it was when asked; the number of replies still on their way. Lets a test play an old
    // reply landing after a newer one.
    void setReplyDelay(int ms) { m_delay = ms; }
    int pendingReplies() const { return m_pending; }
    void reset();

private:
    template<typename F> void later(F &&reply);
    // The status of a change of (profile, app, key) before it is made: "ok" or "invalid-argument".
    QString check(const QString &profileId, const QString &appId, const QString &capability) const;

    QList<CapabilityInfo> m_capabilities;
    QHash<QString, QList<PermissionInfo>> m_permissions; // by profile id
    int m_delay = 0;
    int m_pending = 0;
};
