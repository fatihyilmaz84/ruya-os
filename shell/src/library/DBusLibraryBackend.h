#pragma once

#include "LibraryBackend.h"

#include <QDBusConnection>
#include <QDBusServiceWatcher>

#include <functional>

// Client of org.ruyaos.Library1 (api/dbus/org.ruyaos.Library1.xml) on the system bus, or the
// session bus when RUYA_DBUS=session. The service may start after the shell, so the list is read
// again whenever the name appears.
class DBusLibraryBackend final : public LibraryBackend
{
    Q_OBJECT

public:
    explicit DBusLibraryBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void listItems(const QString &profile) override;
    void rescan(const QString &profile) override;
    void listRunners() override;
    void getRunnerChoice(const QString &profile, const QString &id) override;
    void setRunnerChoice(const QString &profile, const QString &id, const QString &choice) override;
    void resolveRunner(const QString &id, const QString &choice) override;
    void getControllerChoice(int ask, const QString &profile, const QString &id) override;
    void setControllerChoice(const QString &profile, const QString &id, const QString &choice) override;
    void setPreferredInstallation(const QString &profile, const QString &game, const QString &installation) override;
    void linkInstallations(const QString &profile, const QString &a, const QString &b) override;
    void unlinkInstallation(const QString &profile, const QString &installation) override;
    void playWith(const QString &profile, const QString &item) override;
    void playWithCandidates(const QString &profile, const QString &item) override;
    void matchRom(const QString &system, const QStringList &sha1s) override;
    void setPlayWith(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                     quint64 number) override;
    void getHome(const QString &profile) override;
    void setHomeRowHidden(const QString &profile, const QString &row, bool hidden) override;
    void moveHomeRow(const QString &profile, const QString &row, uint index) override;
    void pinItem(const QString &profile, const QString &item) override;
    void unpinItem(const QString &profile, const QString &item) override;
    void movePin(const QString &profile, const QString &item, uint index) override;
    void setItemHidden(const QString &profile, const QString &item, bool hidden) override;
    void getViews(const QString &profile) override;
    void setView(const QString &profile, const QString &page, const LibraryView &view) override;

private:
    // Calls a Library1 method with args; done gets whether it answered with at least outArgs
    // arguments, and those arguments (a failure is logged with the method's name).
    using Answer = std::function<void(bool ok, const QVariantList &out)>;
    void call(const QString &method, const QVariantList &args, int outArgs, Answer done);
    // An installation call (RUY-137): one status string, as installationCallFinished.
    void installationCall(const QString &method, const QString &profile, const QVariantList &args);
    // A Home setter (RUY-1879): one status string, as homeCallFinished for target (its row or item).
    void homeCall(const QString &method, const QString &profile, const QString &target, const QVariantList &args,
                  bool hidden = false);

private slots:
    void listImageApps() override;

private:
    QDBusConnection m_bus;
    QDBusServiceWatcher m_watcher;
};
