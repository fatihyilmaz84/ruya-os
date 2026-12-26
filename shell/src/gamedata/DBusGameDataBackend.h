#pragma once

#include "GameDataBackend.h"

#include <QDBusConnection>
#include <QDBusServiceWatcher>

// Client of org.ruyaos.GameData1 (api/dbus/org.ruyaos.GameData1.xml) on the system bus, or the
// session bus when RUYA_DBUS=session. Shell and root only: ruya-gamedata refuses every other
// caller of Delete, CountEntries, Scan, ScanResult, CancelScan, Import, JobProblems, LocationDrives,
// AddLocation, RemoveLocation and Move.
class DBusGameDataBackend final : public GameDataBackend
{
    Q_OBJECT

public:
    explicit DBusGameDataBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void deleteEntries(quint64 call, const QStringList &ids) override;
    void countEntries(quint64 call, const QVariantMap &filter) override;
    void listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void listManagedEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void systemCounts(quint64 call) override;
    void previewScan(quint64 call, const QString &volume) override;
    void previewResult(quint64 call, const QString &scan) override;
    void cancelPreview(quint64 call, const QString &scan) override;
    void importVolume(quint64 call, const QString &volume, const QString &owner, const QString &scan,
                      const QStringList &systems) override;
    void listJobs(quint64 call) override;
    void jobProblems(quint64 call, const QString &job) override;
    void cancelJob(quint64 call, const QString &job, const QString &profile, bool admin) override;
    void importAvailable(quint64 call) override;
    void listLocations(quint64 call) override;
    void locationDrives(quint64 call) override;
    void addLocation(quint64 call, const QString &volume, const QString &owner) override;
    void removeLocation(quint64 call, const QString &location) override;
    void countMove(quint64 call, const QVariantMap &filter, const QString &location) override;
    void move(quint64 call, const QVariantMap &filter, const QString &location, const QString &owner) override;

private slots:
    void onJobChanged(const QString &owner, const QVariantMap &job);
    void onEntriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed,
                          const QStringList &behind);

private:
    void listFrom(const QString &method, quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit);

    QDBusConnection m_bus;
    QDBusServiceWatcher m_watcher; // ruya-gamedata stopping or starting (serviceLost, serviceStarted)
};
