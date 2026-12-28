#pragma once

#include "StorageBackend.h"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusServiceWatcher>

#include <functional>

// Client of org.ruyaos.Devices1.Storage (api/dbus/org.ruyaos.Devices1.xml) on the system bus,
// or the session bus when RUYA_DBUS=session. The service may start after the shell, so the
// list is read again whenever the name appears. Unverified: no service exists yet.
class DBusStorageBackend final : public StorageBackend
{
    Q_OBJECT

public:
    explicit DBusStorageBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void readVolumes(const std::function<void()> &ended) override;
    void eject(const QString &id) override;
    void saveReport(const QString &id, const QMap<QString, QString> &files) override;
    void refreshUsage() override;
    void scanVolume(const QString &id, bool force) override;
    void cancelScan(const QString &id) override;
    void listFiles(const QString &id, const QString &suffix) override;
    void readFile(const QString &id, const QString &name, quint32 maxBytes) override;
    void refreshFormatDrives() override;
    void refreshFormat() override;
    void format(const QString &token, const QString &filesystem, const QString &label, const QString &adminId,
                const QString &adminPin) override;

private slots:
    void onVolumesChanged();
    void onUsageChanged();
    void onVolumeAdded(const QString &id);
    void onScanChanged(const QString &id);
    void onFormatChanged();

private:
    using Done = std::function<void(const QDBusMessage &reply)>;
    void call(const char *method, const QVariantList &arguments, const Done &done, int timeoutMs = -1);
    void readScan(const QString &id);

    QDBusConnection m_bus;
    QDBusServiceWatcher m_watcher;
};
