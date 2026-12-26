#include "DBusGameDataBackend.h"

#include "DBusValues.h"
#include "GameDataFilter.h"
#include "GameDataImport.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QTimer>

#include <utility>

namespace {
const QString Service = QStringLiteral("org.ruyaos.GameData1");
const QString Path = QStringLiteral("/org/ruyaos/GameData1");
const QString Interface = QStringLiteral("org.ruyaos.GameData1");

// D-Bus's own 25 seconds would say "failed" of a drive that is added, or of games that are deleted from a slow one.
// AddLocation answers when the drive was listed and flushed, Delete when the games' folders were renamed, flushed,
// removed and flushed again. The listing ends after ruya-gamedata's LIST_TIME, the removal after its SETTLE_TIME (its
// contract test holds these numbers to them); renames and flushes have no limit, so a slow drive gets a minute and a half.
constexpr int AddLocationListMs = 30000;
constexpr int DeleteSettleMs = 30000;
constexpr int DriveFlushMs = 90000;

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

// Sends `msg` and calls `done(status, reply)` when the reply is in: `status` is the reply's first
// argument, or "failed" for an error, no reply in `timeoutMs` (-1: D-Bus's own 25 s) or a reply that does not carry
// `values` values (statusOf).
template<typename F>
void ask(const QDBusConnection &bus, QObject *owner, const QDBusMessage &msg, int values, F &&done,
         int timeoutMs = -1)
{
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg, timeoutMs), owner);
    QObject::connect(watcher, &QDBusPendingCallWatcher::finished, owner,
                     [values, done = std::forward<F>(done)](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage reply = w->reply();
        done(ruya::dbus::statusOf(reply, values), reply);
    });
}
} // namespace

DBusGameDataBackend::DBusGameDataBackend(QObject *parent)
    : GameDataBackend(parent)
    , m_bus(chooseBus())
    , m_watcher(Service, m_bus, QDBusServiceWatcher::WatchForOwnerChange, this)
{
    // An owner that goes away (or is replaced at once by a new one) took its scan with it and
    // left its running job to be marked interrupted, both without a signal; a new owner is read
    // again (the pattern of DBusStoreBackend).
    connect(&m_watcher, &QDBusServiceWatcher::serviceOwnerChanged, this,
            [this](const QString &, const QString &oldOwner, const QString &newOwner) {
        if (!oldOwner.isEmpty())
            emit serviceLost();
        if (!newOwner.isEmpty())
            emit serviceStarted();
    });
    m_bus.connect(Service, Path, Interface, QStringLiteral("ScanFinished"), this, SIGNAL(scanFinished(QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("JobChanged"), this,
                  SLOT(onJobChanged(QString, QVariantMap)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("ImportAvailableChanged"), this,
                  SIGNAL(importAvailableChanged(bool)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("LocationsChanged"), this, SIGNAL(locationsChanged()));
    m_bus.connect(Service, Path, Interface, QStringLiteral("EntriesChanged"), this,
                  SLOT(onEntriesChanged(QStringList, QStringList, QStringList, QStringList)));
}

void DBusGameDataBackend::onJobChanged(const QString &owner, const QVariantMap &job)
{
    emit jobChanged({owner, ruya::dbus::plainDict(job)});
}

void DBusGameDataBackend::onEntriesChanged(const QStringList &added, const QStringList &removed,
                                           const QStringList &changed, const QStringList &behind)
{
    // Only the pictures behind some games changed: no list and no count is another.
    if (added.isEmpty() && removed.isEmpty() && changed.isEmpty() && !behind.isEmpty())
        return;
    emit entriesChanged();
}

void DBusGameDataBackend::deleteEntries(quint64 call, const QStringList &ids)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Delete"));
    msg << ids;
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QStringList removed;
        if (status == QLatin1String("ok"))
            removed = reply.arguments().at(1).toStringList();
        emit deleteFinished(call, status, removed);
    }, DeleteSettleMs + DriveFlushMs);
}

void DBusGameDataBackend::countEntries(quint64 call, const QVariantMap &filter)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CountEntries"));
    msg << gameDataWireFilter(filter);
    ask(m_bus, this, msg, 3, [this, call](const QString &status, const QDBusMessage &reply) {
        if (status != QLatin1String("ok")) {
            emit countFinished(call, status, 0, 0);
            return;
        }
        emit countFinished(call, status, reply.arguments().at(1).toULongLong(), reply.arguments().at(2).toULongLong());
    });
}

void DBusGameDataBackend::listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    listFrom(QStringLiteral("ListEntries"), call, filter, offset, limit);
}

void DBusGameDataBackend::listManagedEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    listFrom(QStringLiteral("ManageList"), call, filter, offset, limit);
}

// ListEntries and ManageList take the same arguments and answer the same records (the second also those that need a system).
void DBusGameDataBackend::listFrom(const QString &method, quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, method);
    msg.setArguments(gameDataListArguments(filter, offset, limit));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<QVariantMap> records;
        if (status == QLatin1String("ok"))
            records = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit entriesFinished(call, status, records);
    });
}

void DBusGameDataBackend::systemCounts(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ManageSystems"));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<QVariantMap> systems;
        if (status == QLatin1String("ok")) {
            // a(ssut): (id, display name, entries, bytes)
            const auto arg = reply.arguments().at(1).value<QDBusArgument>();
            arg.beginArray();
            while (!arg.atEnd()) {
                QString id;
                QString name;
                quint32 entries = 0;
                quint64 bytes = 0;
                arg.beginStructure();
                arg >> id >> name >> entries >> bytes;
                arg.endStructure();
                systems.append({{QStringLiteral("id"), id},
                                {QStringLiteral("name"), name},
                                {QStringLiteral("entries"), entries},
                                {QStringLiteral("bytes"), bytes}});
            }
            arg.endArray();
        }
        emit systemCountsFinished(call, status, systems);
    });
}

void DBusGameDataBackend::previewScan(quint64 call, const QString &volume)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Scan"));
    msg << volume;
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        emit previewScanFinished(call, status,
                                 status == QLatin1String("ok") ? reply.arguments().at(1).toString() : QString());
    });
}

void DBusGameDataBackend::previewResult(quint64 call, const QString &scan)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ScanResult"));
    msg << scan;
    ask(m_bus, this, msg, 5, [this, call](const QString &status, const QDBusMessage &reply) {
        QVariantMap result;
        QList<QVariantMap> systems;
        QList<QVariantMap> incomplete;
        QList<QVariantMap> problems;
        if (status == QLatin1String("ok")) {
            // (s, a{sv} Scan record, aa{sv} ScanSystem, aa{sv} ScanIncomplete, aa{sv} ScanProblem records)
            result = ruya::dbus::parseDict(reply.arguments().at(1).value<QDBusArgument>());
            systems = ruya::dbus::parseDicts(reply.arguments().at(2).value<QDBusArgument>());
            incomplete = ruya::dbus::parseDicts(reply.arguments().at(3).value<QDBusArgument>());
            problems = ruya::dbus::parseDicts(reply.arguments().at(4).value<QDBusArgument>());
        }
        emit previewResultFinished(call, status, result, systems, incomplete, problems);
    });
}

void DBusGameDataBackend::cancelPreview(quint64 call, const QString &scan)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CancelScan"));
    msg << scan;
    ask(m_bus, this, msg, 1, [this, call](const QString &status, const QDBusMessage &) {
        emit cancelPreviewFinished(call, status);
    });
}

void DBusGameDataBackend::importVolume(quint64 call, const QString &volume, const QString &owner, const QString &scan,
                                       const QStringList &systems)
{
    const QVariantList arguments = gameDataImportArguments(volume, owner, scan, systems);
    if (arguments.isEmpty()) { // no scan or no group chosen: nothing is sent
        QTimer::singleShot(0, this, [this, call] { emit importFinished(call, QStringLiteral("invalid-argument"), QString()); });
        return;
    }
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Import"));
    msg.setArguments(arguments);
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        emit importFinished(call, status,
                            status == QLatin1String("ok") ? reply.arguments().at(1).toString() : QString());
    });
}

void DBusGameDataBackend::listJobs(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListJobs"));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<GameDataJob> jobs;
        if (status == QLatin1String("ok")) {
            // a(sa{sv}): (owner, Job record), oldest first
            const auto arg = reply.arguments().at(1).value<QDBusArgument>();
            arg.beginArray();
            while (!arg.atEnd()) {
                GameDataJob job;
                arg.beginStructure();
                arg >> job.owner;
                job.record = ruya::dbus::parseDict(arg);
                arg.endStructure();
                jobs.append(job);
            }
            arg.endArray();
        }
        emit jobsListed(call, status, jobs);
    });
}

void DBusGameDataBackend::jobProblems(quint64 call, const QString &job)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("JobProblems"));
    msg << job;
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<QVariantMap> problems;
        if (status == QLatin1String("ok"))
            problems = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit jobProblemsFinished(call, status, problems);
    });
}

void DBusGameDataBackend::cancelJob(quint64 call, const QString &job, const QString &profile, bool admin)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CancelJob"));
    msg << job << profile << admin;
    ask(m_bus, this, msg, 1, [this, call](const QString &status, const QDBusMessage &) {
        emit cancelJobFinished(call, status);
    });
}

void DBusGameDataBackend::importAvailable(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ImportAvailable"));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        emit importAvailableFinished(call, status,
                                     status == QLatin1String("ok") && reply.arguments().at(1).toBool());
    });
}

void DBusGameDataBackend::listLocations(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("ListLocations"));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<QVariantMap> locations;
        if (status == QLatin1String("ok"))
            locations = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit locationsFinished(call, status, locations);
    });
}

void DBusGameDataBackend::locationDrives(quint64 call)
{
    const auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("LocationDrives"));
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        QList<QVariantMap> drives;
        if (status == QLatin1String("ok"))
            drives = ruya::dbus::parseDicts(reply.arguments().at(1).value<QDBusArgument>());
        emit locationDrivesFinished(call, status, drives);
    });
}

void DBusGameDataBackend::addLocation(quint64 call, const QString &volume, const QString &owner)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("AddLocation"));
    msg << volume << owner << QVariantMap();
    ask(m_bus, this, msg, 3, [this, call](const QString &status, const QDBusMessage &reply) {
        const bool added = status == QLatin1String("ok");
        emit addLocationFinished(call, status, added ? reply.arguments().at(1).toString() : QString(),
                                 added ? reply.arguments().at(2).toString() : QString());
    }, AddLocationListMs + DriveFlushMs);
}

void DBusGameDataBackend::removeLocation(quint64 call, const QString &location)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("RemoveLocation"));
    msg << location << QVariantMap();
    ask(m_bus, this, msg, 1, [this, call](const QString &status, const QDBusMessage &) {
        emit removeLocationFinished(call, status);
    });
}

void DBusGameDataBackend::countMove(quint64 call, const QVariantMap &filter, const QString &location)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("CountMove"));
    msg << gameDataWireFilter(filter) << location;
    ask(m_bus, this, msg, 7, [this, call](const QString &status, const QDBusMessage &reply) {
        QVariantMap count = gameDataMoveCount(0, 0, 0, 0, 0, QString());
        if (status == QLatin1String("ok")) {
            const QVariantList a = reply.arguments();
            count = gameDataMoveCount(a.at(1).toUInt(), a.at(2).toULongLong(), a.at(3).toULongLong(), a.at(4).toUInt(),
                                      a.at(5).toUInt(), a.at(6).toString());
        }
        emit countMoveFinished(call, status, count);
    });
}

void DBusGameDataBackend::move(quint64 call, const QVariantMap &filter, const QString &location, const QString &owner)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, QStringLiteral("Move"));
    msg << gameDataWireFilter(filter) << location << owner << QVariantMap();
    ask(m_bus, this, msg, 2, [this, call](const QString &status, const QDBusMessage &reply) {
        emit moveFinished(call, status, status == QLatin1String("ok") ? reply.arguments().at(1).toString() : QString());
    });
}
