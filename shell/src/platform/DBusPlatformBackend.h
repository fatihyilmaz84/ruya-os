#pragma once

#include "PlatformBackend.h"

#include <QDBusConnection>

// Client of org.ruyaos.Platform1.Manage (api/dbus/org.ruyaos.Platform1.xml) on the system bus, or
// the session bus when RUYA_DBUS=session. The service has no change signal: the facade asks again
// when it needs the lists.
class DBusPlatformBackend final : public PlatformBackend
{
    Q_OBJECT

public:
    explicit DBusPlatformBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void listCapabilities() override;
    void listPermissions(const QString &profileId) override;
    void setPermission(const QString &profileId, const QString &appId, const QString &capability,
                       bool allowed) override;
    void clearPermission(const QString &profileId, const QString &appId, const QString &capability) override;
    void listAccessRequests() override;
    void answerManage(const QString &request, const QString &status, const QString &job) override;
    void answerAccess(const QString &request, const QString &choice, const QStringList &ids) override;
    void heldOpen() override;

private slots:
    void onAccessRequested(const QString &request, const QString &profile, const QString &app,
                           const QString &scope, const QVariantMap &args);
    void onManageRequested(const QString &request, const QString &profile, const QString &app,
                           const QString &action, const QVariantMap &args);

private:
    QDBusConnection m_bus;
};
