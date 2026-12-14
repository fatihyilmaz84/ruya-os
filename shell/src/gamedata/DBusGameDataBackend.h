#pragma once

#include "GameDataBackend.h"

#include <QDBusConnection>

// Client of org.ruyaos.GameData1 (api/dbus/org.ruyaos.GameData1.xml) on the system bus, or the
// session bus when RUYA_DBUS=session. Shell and root only: ruya-gamedata refuses every other
// caller of Delete and CountEntries.
class DBusGameDataBackend final : public GameDataBackend
{
    Q_OBJECT

public:
    explicit DBusGameDataBackend(QObject *parent = nullptr);

    bool isMock() const override { return false; }
    void deleteEntries(quint64 call, const QStringList &ids) override;
    void countEntries(quint64 call, const QVariantMap &filter) override;
    void listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit) override;
    void systemCounts(quint64 call) override;

private:
    QDBusConnection m_bus;
};
