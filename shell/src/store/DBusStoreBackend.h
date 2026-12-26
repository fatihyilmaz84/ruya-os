#pragma once

#include "StoreBackend.h"

#include <QDBusConnection>
#include <QDBusServiceWatcher>

// Client of org.ruyaos.Store1 (api/dbus/org.ruyaos.Store1.xml) on the system bus, or the session
// bus when RUYA_DBUS=session. The service may start after the shell, so the lists and the job
// table are read again whenever the name appears. Rollback, ListRemotes and AddRemote have no caller yet and no
// method here.
class DBusStoreBackend final : public StoreBackend
{
    Q_OBJECT

public:
    explicit DBusStoreBackend(QObject *parent = nullptr);

    // The App record (a{sv}) of the contract as the shell holds it; parseApps and GetApp's reply use it.
    static AppInfo appFromRecord(const QVariantMap &record);

    bool isMock() const override { return false; }
    void refresh() override;
    void search(const QString &query, bool gamepadOnly, uint limit) override;
    void install(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen) override;
    void uninstall(const QString &id, bool deleteData) override;
    void update(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen) override;
    void getApp(const QString &id) override;
    void listJobs() override;
    void getPermissions(const QString &id) override;
    void getWithdrawnCounts() override;
    void withdrawPermission(const QString &id, const QString &key) override;
    void restorePermission(const QString &id, const QString &key) override;
    void resetPermissions(const QString &id) override;
    void pauseJob(const QString &job) override;
    void resumeJob(const QString &job) override;
    void cancelJob(const QString &job) override;
    void moveJob(const QString &job, uint position) override;
    void getDownloadStats(uint days) override;

private slots:
    void onJobChanged(const QVariantMap &job);
    void onJobFinished(const QString &job, const QString &status);

private:
    // Install, Uninstall and Update all answer (status, job).
    void startJob(const QString &method, const QString &id, const QVariantList &args);
    // PauseJob, ResumeJob, CancelJob and MoveJob all answer (status).
    void jobAction(const QString &method, const QString &action, const QString &job, const QVariantList &args);
    // WithdrawPermission, RestorePermission and ResetPermissions all answer (status).
    void changePermission(const QString &method, const QString &id, const QString &key, const QVariantList &args);

    QDBusConnection m_bus;
    QDBusServiceWatcher m_watcher;
};
