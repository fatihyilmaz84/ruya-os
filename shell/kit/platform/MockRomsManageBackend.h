#pragma once

#include "MockManagerDoor.h"

#include <QHash>
#include <functional>
#include <QList>
#include <QPointer>
#include <QSet>
#include <QStringList>
#include <QVariantMap>

#include <atomic>
#include <memory>

// org.ruyaos.Platform1.RomsManage as ruya-platform serves it (services/ruya-platform/src/roms_manage.rs),
// over an in-memory collection of five entries in three systems (a three-file single ROM, a multi-disc
// m3u set, an unidentified dump and an entry that needs a system). What the service does, the mock does:
// - the gate on every member, before any argument is read: an admitted caller (mockAdmit) that is no
//   guest (mockRole), then an admin for FixMatch, SetSystem, Delete, SetSetting, DeleteArtwork, Move,
//   AddLocation and RemoveLocation; anything else "not-allowed";
// - SetSystem files what it can and answers the others in `kept`: an unknown entry, and a copy of an entry the
//   system has (the same members' sha1s); a filed one loses its match and its art;
// - DeleteArtwork empties every entry's `art` (mockPut gives one a token) and names those entries in
//   EntriesChanged's `changed`;
// - OpenArt gives 1 to 32 ids' covers, each id once, with the entry's token and a file, and leaves out those without;
// - the arguments' forms ("invalid-argument"), "not-found" for an unknown entry or job;
// - HasApp asks the game (its system's apps and its own ports), DefaultApp the system alone (setApps());
// - requests (StartImport, Delete, Play, ChooseDefaultApp, Move, AddLocation, RemoveLocation) answer (status, request) at once,
//   one open per instance ("busy");
//   the shell's answer is the test's (answer()), and ManageResponse goes out only after the call
//   replied its id;
// - the signals reach only a connection that called Lifecycle.Register (MockDoorConnection) and still
//   passes the gate when they are sent; EntriesChanged carries at most 500 ids, else all three empty.
// A status word set with setFailure() stands for what the service or GameData1 would answer (MockManagerDoor.h).
class MockRomsManageBackend final : public MockManagerDoor
{
    Q_OBJECT

public:
    explicit MockRomsManageBackend(MockDoorConnection *connection, QObject *parent = nullptr);

    void call(int call, const ruya::platform1::Member &member, const QVariantList &args) override;

    // Tests only.
    // "entries-changed" (value: {added, removed, changed}), "job-changed" (value: a ManageJob record,
    // kept by its id; one that ends a move of answer() "ok" puts the games at their new place), "locations-changed",
    // "import-available" (value: whether a drive is mounted), "drive-location" (value: {state, id, name, free, ids}: a
    // location on a drive, "present", "read-only" or "absent", or "none": it goes, and its entries are inside. `id`, 32 hex
    // digits, tells several apart, without it the mock's own; `ids` are the entries on it. What is left out stays as it was,
    // at first "Mock drive" with 64 GiB free and no entry. LocationsChanged, and EntriesChanged for the entries that changed
    // their location or their `available`).
    // False for an unknown event or state.
    bool fire(const QString &event, const QVariant &value);
    // The caller's profile role: "admin" (the default), "standard" or "guest". False for another word.
    bool setRole(const QString &role);
    // The entries whose files SetSystem cannot move: they are in `kept` as "failed".
    void setKept(const QStringList &ids) { m_kept = ids; }
    // The shell's answer to the open request (Manage.AnswerManage): `status` one the request may end with;
    // "ok" carries it out (Delete removes the entries; StartImport starts an import job; a Play changes nothing
    // here: the shell starts the game; ChooseDefaultApp chooses the system's first app that is not the chosen one; Move
    // starts a move job, which stays running and moves nothing, and none when all is there already; AddLocation makes the
    // drive "present" with what was on it; RemoveLocation takes the drive's entries and the drive away).
    // False when no request is open or the status is no answer.
    bool answer(const QString &status);
    QString openRequest() const { return m_open.id; }
    // The open request's action and entry ids ({action, ids}, a ChooseDefaultApp's `system`, a Move's `filter` and
    // `location` and a RemoveLocation's `location` too), {} when none is open.
    QVariantMap openAction() const
    {
        if (m_open.id.isEmpty())
            return {};
        QVariantMap shown{{QStringLiteral("action"), m_open.action}, {QStringLiteral("ids"), m_open.ids}};
        if (!m_open.system.isEmpty())
            shown.insert(QStringLiteral("system"), m_open.system);
        if (m_open.action == QLatin1String("move"))
            shown.insert(QStringLiteral("filter"), m_open.filter);
        if (!m_open.location.isEmpty())
            shown.insert(QStringLiteral("location"), m_open.location);
        return shown;
    }
    void reset();
    // Empties the collection (a first run's library): no entry, the systems stay; EntriesChanged names the
    // removed ids, as a Delete's does (more than 500: all three empty, "list again").
    void clear();
    // Adds or changes entries: each record needs an `id` (32 hex digits) and may carry any ManageEntry key (title,
    // system, discs, available, identified, members, missing, ...); a new id starts from a one-file single ROM, a known
    // id keeps what the record does not name. EntriesChanged names the added and the changed ids (all three empty
    // when more than 500 are named, as the door sends it). Tests only: a library of any size, an incomplete set.
    void put(const QVariantList &records);
    // Removes the entries with these ids (an unknown id is ignored); EntriesChanged names the removed ones.
    void remove(const QStringList &ids);
    // Replaces the systems (`{id, name}` records, the systems file's order; a record with an id outside
    // `[a-z0-9_]{1,32}` or no name is ignored). Entries are kept. Tests only: the image's table has more than a hundred.
    void setSystems(const QVariantList &records);
    // The titles of the apps of `item`: for "system:<id>" the system's, with the one a player chose; for "rom:<id>" the
    // ports made for that game. False for an unknown item, or a choice that is not one of them.
    bool setApps(const QString &item, const QStringList &names, const QString &chosen);
    // What OpenArt gives for `id` instead of its cover: "left-out", "newer", "broken", "huge", "300x200" (a cover of
    // that size); "": its cover.
    void setArt(const QString &id, const QString &kind);
    // {calls: a list of id lists, files: the files given that are still open}.
    QVariantMap artState() const;

private:
    struct Request
    {
        QString id;
        QString action;   // "start-import" | "delete" | "play" | "choose-default-app" | "move" | "add-location" | "remove-location"
        QStringList ids;  // Delete's entries; Play's one id
        QString system;   // ChooseDefaultApp's
        QVariantMap filter{};   // Move's
        QString location{};     // Move's and RemoveLocation's
    };
    struct Apps
    {
        QStringList names;
        QString chosen;   // "": nobody chose
    };
    struct Response
    {
        QString request;
        QString status;
        QString job;
    };

    bool admitted() const override { return MockManagerDoor::admitted() && m_role != QLatin1String("guest"); }
    QString gate(const ruya::platform1::Member &member) const;
    QString handle(const QString &name, const QVariantList &args, QVariantList &values);
    QString openRequestFor(const Request &request, QVariantList &values);
    bool isSystem(const QVariant &v) const;
    bool isFilter(const QVariantMap &filter) const;
    QList<QVariantMap> taken(const QVariantMap &filter) const;
    QStringList idsAt(const QString &location) const;
    void startJob(const QString &id, const QString &kind, const QString &title, const QString &location, const QString &phase);
    Apps appsOf(const QString &system) const;
    // EntriesChanged with the contract's cap: more than MaxPage ids over the three lists send all three
    // empty ("list again").
    void sendEntriesChanged(QStringList added, QStringList removed, QStringList changed);
    void flushResponses();
    struct Drive
    {
        QString id;
        QString name;
        QString state;   // "present" | "read-only" | "absent"
        qulonglong free = 0;
    };
    bool setDriveLocation(const QVariantMap &value);
    Drive *drive(const QString &id);
    bool place(QVariantMap &entry, const QString &location);
    void finishMove(const QString &job);
    QVariantMap locationRecord(const QString &id);
    QVariantMap *entry(const QString &id);
    QVariantMap *job(const QString &id);
    QVariantList candidatesFor(const QVariantMap &entry, const QString &query) const;

    QString m_role = QStringLiteral("admin");
    QStringList m_kept;
    QList<QPair<QString, QString>> m_systems;   // (id, name), the systems file's order
    QHash<QString, Apps> m_apps;                // by item, "system:<id>" or "rom:<id>"
    QList<QVariantMap> m_entries;
    QSet<QString> m_ownTitles;
    QList<QVariantMap> m_rows;                  // the identification tables' rows (Candidate records)
    QVariantMap m_settings;
    QList<QVariantMap> m_jobs;
    bool m_importAvailable = false;
    QList<Drive> m_drives;                      // the locations on drives, in the order they were added
    QHash<QString, Request> m_moves;            // by job: the moves that run
    Request m_open;
    QSet<QString> m_replied;                    // requests whose call replied its id
    QList<Response> m_outbox;                   // responses waiting for that reply
    quint64 m_nextId = 0;
    QHash<QString, QString> m_art;              // id: setArt's kind
    QVariantList m_artCalls;
    std::shared_ptr<std::atomic_int> m_openFiles = std::make_shared<std::atomic_int>(0);
};
