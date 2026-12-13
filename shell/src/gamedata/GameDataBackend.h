#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>

// Transport behind the GameData QML singleton: org.ruyaos.GameData1 over D-Bus
// (api/dbus/org.ruyaos.GameData1.xml), or an in-memory mock. Results arrive asynchronously through
// signals, so QML code behaves the same with either. Status strings: see the XML ("ok",
// "invalid-argument", "busy", "failed"; a call that fails on the bus is "failed").
//
// Each call carries a number the facade chose, and its result signal repeats it: a caller knows
// which of its calls an answer is (the same facade serves the manager requests today and the
// import sheet later). The shell-only members the shell calls: Delete and CountEntries; the
// import calls (Import, ListJobs, JobChanged) join here with RUY-1492.
class GameDataBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Deletes the entries `ids` (1 to 500; the player confirmed). The result lists the ids removed.
    virtual void deleteEntries(quint64 call, const QStringList &ids) = 0;
    // How many entries `filter` takes and how many bytes they hold (ListEntries' filter).
    virtual void countEntries(quint64 call, const QVariantMap &filter) = 0;

signals:
    void deleteFinished(quint64 call, const QString &status, const QStringList &removed);
    void countFinished(quint64 call, const QString &status, quint64 entries, quint64 bytes);
};
