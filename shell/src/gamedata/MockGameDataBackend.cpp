#include "MockGameDataBackend.h"

#include "GameDataFilter.h"
#include "GameDataImport.h"
#include "ProfileId.h"

#include <QPair>
#include <QRegularExpression>
#include <QTimer>

#include <algorithm>
#include <utility>

namespace {
constexpr qsizetype MaxIds = 500; // GameData1: 1 to 500 ids
constexpr qsizetype MaxProblems = 16; // JobProblems names the first 16
constexpr quint32 MaxPage = 500;  // ListEntries caps `limit`
constexpr quint64 MiB = 1024 * 1024;
constexpr quint64 MockRate = 24'000'000; // an import's rate_bps

using Files = QList<QPair<QString, quint64>>;

QString idOf(int n)
{
    return QString::number(n, 16).rightJustified(32, QLatin1Char('0'));
}

QVariantMap hashesOf(const QString &sha1)
{
    return {{QStringLiteral("sha1"), sha1}};
}

quint64 bytesOf(const QVariantMap &record)
{
    quint64 bytes = 0;
    for (const QVariant &member : record.value(QStringLiteral("members")).toList())
        bytes += member.toMap().value(QStringLiteral("size")).toULongLong();
    return bytes;
}

// The service's Entry record plus `identified` and `missing`. Each member has its own sha1 (the
// entry's id and the member's number); `primary` is the member whose sha1 is the record's (never
// the first of a set: its descriptor is).
QVariantMap recordOf(int n, const QString &system, const QString &title, const QString &region, const Files &files,
                     int primary, int discs, bool available, bool identified, const QStringList &missing = {})
{
    const QString id = idOf(n);
    QVariantList members;
    QString sha1;
    for (int i = 0; i < files.size(); ++i) {
        const QString memberSha1 = id + QStringLiteral("%1").arg(i, 8, 16, QLatin1Char('0'));
        members.append(QVariantMap{{QStringLiteral("name"), files.at(i).first},
                                   {QStringLiteral("size"), files.at(i).second},
                                   {QStringLiteral("hashes"), hashesOf(memberSha1)}});
        if (i == primary)
            sha1 = memberSha1;
    }
    QVariantMap record{{QStringLiteral("id"), id},
                       {QStringLiteral("title"), title},
                       {QStringLiteral("system"), system},
                       {QStringLiteral("hashes"), hashesOf(sha1)},
                       {QStringLiteral("header"), 0u},
                       {QStringLiteral("members"), members},
                       {QStringLiteral("discs"), quint32(discs)},
                       {QStringLiteral("available"), available},
                       {QStringLiteral("identified"), identified},
                       {QStringLiteral("art"), QString()},
                       {QStringLiteral("missing"), missing}};
    if (!region.isEmpty())
        record.insert(QStringLiteral("region"), region);
    return record;
}

// The systems of the mock's systems.toml: id and display name, in the file's order.
const QList<QPair<QString, QString>> &systemTable()
{
    static const QList<QPair<QString, QString>> table{{QStringLiteral("snes"), QStringLiteral("Super Nintendo")},
                                                       {QStringLiteral("n64"), QStringLiteral("Nintendo 64")},
                                                       {QStringLiteral("psx"), QStringLiteral("PlayStation")},
                                                       {QStringLiteral("megadrive"), QStringLiteral("Mega Drive")},
                                                       {QStringLiteral("gba"), QStringLiteral("Game Boy Advance")},
                                                       {QStringLiteral("dreamcast"), QStringLiteral("Dreamcast")}};
    return table;
}

QVariantMap scanSystem(const QString &system, quint32 games, quint32 multiDisc, quint64 bytes, quint32 unchecked = 0)
{
    return {{QStringLiteral("system"), system},
            {QStringLiteral("games"), games},
            {QStringLiteral("multi_disc"), multiDisc},
            {QStringLiteral("bytes"), bytes},
            {QStringLiteral("unchecked"), unchecked},
            {QStringLiteral("duplicates"), 0u},
            {QStringLiteral("room"), bytes}};
}

// A ScanProblem record.
QVariantMap problemRecord(const QString &file, const QString &member, const QString &reason, const QString &code)
{
    return {{QStringLiteral("file"), file},
            {QStringLiteral("member"), member},
            {QStringLiteral("reason"), reason},
            {QStringLiteral("code"), code}};
}

// The default drive of a scan: three groups (one multi-disc set, an entry only the import can check), a
// duplicate, two files that are not games, an incomplete set and two files the import would refuse.
QVariantMap defaultScan()
{
    return {{QStringLiteral("result"), QVariantMap{{QStringLiteral("files"), 14u},
                                                   {QStringLiteral("folders"), 3u},
                                                   {QStringLiteral("duplicates"), 1u},
                                                   {QStringLiteral("not_games"), 2u},
                                                   {QStringLiteral("incomplete"), 1u},
                                                   {QStringLiteral("problems"), 2u}}},
            {QStringLiteral("systems"), QVariantList{scanSystem(QStringLiteral("snes"), 3, 0, 12 * MiB),
                                                     scanSystem(QStringLiteral("psx"), 2, 1, 1950 * MiB),
                                                     scanSystem(QString(), 1, 0, 700 * MiB, 1)}},
            {QStringLiteral("incomplete"),
             QVariantList{QVariantMap{{QStringLiteral("title"), QStringLiteral("Mock Chronicle")},
                                      {QStringLiteral("missing"), QStringList{QStringLiteral("Mock Chronicle (Disc 2).chd")}}}}},
            {QStringLiteral("problems"),
             QVariantList{problemRecord(QStringLiteral("zip/Locked.zip"), QString(), QStringLiteral("unsupported"),
                                        QStringLiteral("unsupported-archive")),
                          problemRecord(QStringLiteral("snes/Pack.7z"), QStringLiteral("Mock Quest (USA).sfc"),
                                        QStringLiteral("too-large"), QStringLiteral("member-too-large"))}}};
}

// A list of records from a QML array or a C++ list.
QList<QVariantMap> recordList(const QVariant &value)
{
    QList<QVariantMap> out;
    for (const QVariant &item : value.toList())
        out.append(item.toMap());
    return out;
}

const QString RomImport = QStringLiteral("rom-import");
const QString RomMove = QStringLiteral("rom-move");
const QString RomCheck = QStringLiteral("rom-check");
const QString Internal = QStringLiteral("internal");
constexpr quint64 DriveFree = 64 * 1024 * MiB; // of a location on a drive that can be written to
constexpr quint64 MockDriveSize = 1024 * 1024 * MiB;

// What a finished job did (the Job record's counts).
struct JobCounts
{
    quint32 added = 0;
    quint32 duplicates = 0;
    quint32 notGames = 0;
    quint32 problems = 0;
    quint64 bytesAdded = 0;
    quint32 moved = 0;
    quint64 bytesMoved = 0;
};

// Where a job's games come from and go (the XML's `from` and `location`).
struct JobRoute
{
    QString from;
    QString location;
};

// A job's Job record (the XML's keys) at one step.
QVariantMap jobRecord(const QString &id, const QString &kind, const QString &title, const JobRoute &route,
                      const QString &state, const QString &status, const QString &reason, const QString &phase, quint64 bytesDone,
                      quint64 bytesTotal, const JobCounts &counts = {})
{
    const bool ended = state == QLatin1String("finished");
    // A check has the rate of what it reads.
    const bool hasRate = !ended && (phase == QLatin1String("copy") || kind == RomCheck);
    const quint64 rate = hasRate && bytesDone > 0 ? MockRate : 0;
    // The service's percent: 100 is a job that ended ok, and no other.
    const quint64 percent = ended && status == QLatin1String("ok") ? 100
        : bytesTotal > 0                                           ? std::min<quint64>(99, bytesDone * 100 / bytesTotal)
                                                                   : 0;
    return {{QStringLiteral("id"), id},
            {QStringLiteral("kind"), kind},
            {QStringLiteral("title"), title},
            {QStringLiteral("from"), route.from},
            {QStringLiteral("location"), route.location},
            {QStringLiteral("state"), state},
            {QStringLiteral("status"), status},
            {QStringLiteral("reason"), reason},
            {QStringLiteral("phase"), phase},
            {QStringLiteral("percent"), quint32(percent)},
            {QStringLiteral("bytes_done"), bytesDone},
            {QStringLiteral("bytes_total"), bytesTotal},
            {QStringLiteral("rate_bps"), rate},
            {QStringLiteral("eta_s"), quint32(rate > 0 ? (bytesTotal - bytesDone + rate - 1) / rate : 0)},
            {QStringLiteral("started"), qint64(1765000000)},
            {QStringLiteral("finished"), qint64(ended ? 1765000060 : 0)},
            {QStringLiteral("added"), counts.added},
            {QStringLiteral("bytes_added"), counts.bytesAdded},
            {QStringLiteral("duplicates"), counts.duplicates},
            {QStringLiteral("not_games"), counts.notGames},
            {QStringLiteral("problems"), counts.problems},
            {QStringLiteral("moved"), counts.moved},
            {QStringLiteral("bytes_moved"), counts.bytesMoved}};
}

// The running job `record` ended with `status`: its phase and bytes stay what they were.
QVariantMap endedAsItWas(const QVariantMap &record, const QString &status, const QString &reason, const JobCounts &counts)
{
    return jobRecord(record.value(QStringLiteral("id")).toString(), record.value(QStringLiteral("kind")).toString(),
                     record.value(QStringLiteral("title")).toString(),
                     {record.value(QStringLiteral("from")).toString(), record.value(QStringLiteral("location")).toString()},
                     QStringLiteral("finished"), status, reason,
                     record.value(QStringLiteral("phase")).toString(), record.value(QStringLiteral("bytes_done")).toULongLong(),
                     record.value(QStringLiteral("bytes_total")).toULongLong(), counts);
}

// The service's own order: system, then title, then id.
void sortLikeTheService(QList<QVariantMap> &records)
{
    std::sort(records.begin(), records.end(), [](const QVariantMap &a, const QVariantMap &b) {
        for (const char *key : {"system", "title", "id"}) {
            const int order = a.value(QLatin1String(key)).toString().compare(b.value(QLatin1String(key)).toString());
            if (order != 0)
                return order < 0;
        }
        return false;
    });
}

// The service's grammars (services/ruya-ids): a system id, and a lowercase hex string of a size (a
// sha1: 40, an entry id: 32).
bool validSystem(const QString &id)
{
    if (id.isEmpty() || id.size() > 32 || id == QLatin1String("all") || id == QLatin1String("manage"))
        return false;
    return std::all_of(id.cbegin(), id.cend(), [](QChar c) {
        return (c >= QLatin1Char('a') && c <= QLatin1Char('z')) || (c >= QLatin1Char('0') && c <= QLatin1Char('9'))
            || c == QLatin1Char('_');
    });
}

bool validHex(const QString &value, qsizetype size)
{
    return value.size() == size && std::all_of(value.cbegin(), value.cend(), [](QChar c) {
        return (c >= QLatin1Char('0') && c <= QLatin1Char('9')) || (c >= QLatin1Char('a') && c <= QLatin1Char('f'));
    });
}

// An `as` of the filter: a string list (a QML array is a QVariantList of strings), at most 500
// values of `size` lowercase hex digits.
bool hexList(const QVariant &value, qsizetype size, QStringList *out)
{
    QStringList list;
    if (value.metaType().id() == QMetaType::QStringList) {
        list = value.toStringList();
    } else if (value.metaType().id() == QMetaType::QVariantList) {
        for (const QVariant &item : value.toList()) {
            if (item.metaType().id() != QMetaType::QString)
                return false;
            list.append(item.toString());
        }
    } else {
        return false;
    }
    if (list.size() > MaxIds
        || !std::all_of(list.cbegin(), list.cend(), [size](const QString &s) { return validHex(s, size); }))
        return false;
    *out = list;
    return true;
}
} // namespace

MockGameDataBackend::MockGameDataBackend(QObject *parent)
    : GameDataBackend(parent)
{
    reset();
}

void MockGameDataBackend::reset()
{
    const QString snes = QStringLiteral("snes");
    const QString n64 = QStringLiteral("n64");
    const QString psx = QStringLiteral("psx");
    const QString megadrive = QStringLiteral("megadrive");
    const QString gba = QStringLiteral("gba");
    const QString usa = QStringLiteral("USA");
    const QString europe = QStringLiteral("Europe");
    const QString japan = QStringLiteral("Japan");

    m_records.clear();
    // Three that tests name: ids 1 to 3, sizes 4, 700 and 32 MiB.
    m_records.append(recordOf(1, snes, QStringLiteral("Mock Quest"), usa, {{QStringLiteral("mock-quest.sfc"), 4 * MiB}},
                              0, 1, true, true));
    m_records.append(recordOf(2, psx, QStringLiteral("Mock Racer"), europe,
                              {{QStringLiteral("mock-racer.iso"), 700 * MiB}}, 0, 1, true, true));
    m_records.append(recordOf(3, n64, QStringLiteral("Mock Kart 64"), europe,
                              {{QStringLiteral("mock-kart.z64"), 32 * MiB}}, 0, 1, true, true));
    // A 3-disc set: the playlist first, then each disc (the primary is the first disc).
    m_records.append(recordOf(4, psx, QStringLiteral("Mock Saga"), usa,
                              {{QStringLiteral("Mock Saga.m3u"), 96},
                               {QStringLiteral("Mock Saga (Disc 1).chd"), 650 * MiB},
                               {QStringLiteral("Mock Saga (Disc 2).chd"), 650 * MiB},
                               {QStringLiteral("Mock Saga (Disc 3).chd"), 650 * MiB}},
                              1, 3, true, true));
    // An incomplete set: the second disc cannot be found, so the entry cannot be opened.
    m_records.append(recordOf(5, psx, QStringLiteral("Mock Chronicle"), europe,
                              {{QStringLiteral("Mock Chronicle.m3u"), 96},
                               {QStringLiteral("Mock Chronicle (Disc 1).chd"), 400 * MiB},
                               {QStringLiteral("Mock Chronicle (Disc 2).chd"), 400 * MiB},
                               {QStringLiteral("Mock Chronicle (Disc 3).chd"), 400 * MiB}},
                              1, 3, false, true, {QStringLiteral("Mock Chronicle (Disc 2).chd")}));
    // An unidentified file: its title is the file stem and the identification table gave no region.
    m_records.append(recordOf(6, gba, QStringLiteral("homebrew-demo"), QString(),
                              {{QStringLiteral("homebrew-demo.gba"), 2 * MiB}}, 0, 1, true, false));
    // Thirty-six more: five systems in turn, regions in turn, sizes of 1 to 50 MiB.
    const QStringList systems{snes, n64, psx, megadrive, gba};
    const QStringList regions{usa, europe, japan};
    for (int i = 0; i < 36; ++i) {
        const QString number = QStringLiteral("%1").arg(i + 1, 2, 10, QLatin1Char('0'));
        m_records.append(recordOf(0x1000 + i, systems.at(i % systems.size()), QStringLiteral("Mock Game ") + number,
                                  regions.at(i % regions.size()),
                                  {{QStringLiteral("mock-game-") + number + QStringLiteral(".rom"),
                                    quint64((i * 7) % 50 + 1) * MiB}},
                                  0, 1, true, true));
    }
    sortLikeTheService(m_records);
    m_calls.clear();
    m_fault.clear();
    m_delay = 0;

    m_scanSpec.clear();
    m_holdScan = false;
    m_hasScan = false;
    m_scan = HeldScan();
    m_unplugged.clear();
    m_drives.clear();
    m_driveFacts.clear();
    m_check.clear();
    m_move.clear();
    m_locations.clear();
    m_locationCount = 0;
    m_free = 64 * 1024 * MiB;
    m_leftDuringMove = 0;
    m_open.clear();
    m_available = false;
    m_jobFailure.clear();
    m_holdJob = false;
    m_jobOvertakes = false;
    m_jobs.clear();
    m_jobProblems.clear();
    m_steps.clear();
    m_stepJob.clear();
    m_jobTarget.clear();
    m_placed.clear();
    m_places.clear();
    m_left.clear();
}

void MockGameDataBackend::setEntries(const QMap<QString, quint64> &entries)
{
    m_records.clear();
    int n = 0;
    for (auto it = entries.cbegin(); it != entries.cend(); ++it, ++n) {
        QVariantMap record = recordOf(n + 1, QStringLiteral("snes"), QStringLiteral("Entry %1").arg(n + 1), QString(),
                                      {{QStringLiteral("entry.sfc"), it.value()}}, 0, 1, true, true);
        record.insert(QStringLiteral("id"), it.key());
        m_records.append(record);
    }
    sortLikeTheService(m_records);
}

void MockGameDataBackend::addNeedsSystem(const QStringList &ids)
{
    for (const QString &id : ids) {
        // Each file its own sha1, one that no entry of the collection has.
        const QString name = QStringLiteral("file-") + id.right(4);
        QVariantMap record = recordOf(100000 + int(m_records.size()), QString(), name, QString(),
                                      {{QStringLiteral("roms/%1.bin").arg(name), 2048}}, 0, 1, true, true);
        record.insert(QStringLiteral("id"), id);
        m_records.append(record);
    }
    sortLikeTheService(m_records);
}

void MockGameDataBackend::addCopy(const QString &id, const QString &of, bool dropped)
{
    const auto original = std::find_if(m_records.cbegin(), m_records.cend(), [&of](const QVariantMap &record) {
        return record.value(QStringLiteral("id")).toString() == of;
    });
    if (original == m_records.cend())
        return;
    QVariantMap record = *original;
    QVariantList members;
    const QVariantList files = record.value(QStringLiteral("members")).toList();
    for (qsizetype i = 0; i < files.size() - (dropped ? 1 : 0); ++i) {
        QVariantMap member = files.at(i).toMap();
        member.insert(QStringLiteral("name"), QStringLiteral("copy-%1-%2.bin").arg(id.right(4)).arg(i));
        members.prepend(member);
    }
    record.insert(QStringLiteral("id"), id);
    record.insert(QStringLiteral("title"), QStringLiteral("file-") + id.right(4));
    record.insert(QStringLiteral("system"), QString());
    record.insert(QStringLiteral("members"), members);
    m_records.append(record);
    sortLikeTheService(m_records);
}

QMap<QString, quint64> MockGameDataBackend::entries() const
{
    QMap<QString, quint64> out;
    for (const QVariantMap &record : m_records)
        out.insert(record.value(QStringLiteral("id")).toString(), bytesOf(record));
    return out;
}

template<typename F> void MockGameDataBackend::later(F &&reply)
{
    ++m_pending;
    QTimer::singleShot(qMax(0, m_delay), this, [this, reply = std::forward<F>(reply)] {
        --m_pending;
        reply();
    });
}

bool MockGameDataBackend::takes(const QVariantMap &filter, QList<QVariantMap> *taken, bool managed) const
{
    QString system;
    QStringList sha1s;
    QStringList ids;
    bool bySystem = false;
    bool bySha1 = false;
    bool byId = false;
    QString place;
    for (auto it = filter.cbegin(); it != filter.cend(); ++it) {
        if (it.key() == QLatin1String("system")) {
            if (it.value().metaType().id() != QMetaType::QString || !validSystem(it.value().toString()))
                return false;
            system = it.value().toString();
            bySystem = true;
        } else if (it.key() == QLatin1String("sha1s")) {
            if (!hexList(it.value(), 40, &sha1s))
                return false;
            bySha1 = true;
        } else if (it.key() == QLatin1String("ids")) {
            if (!hexList(it.value(), 32, &ids))
                return false;
            byId = true;
        } else if (managed && it.key() == QLatin1String("location")) {
            place = it.value().toString();
            if (it.value().metaType().id() != QMetaType::QString || (place != Internal && !validHex(place, 32)))
                return false;
        } else {
            return false;
        }
    }
    for (const QVariantMap &record : m_records) {
        const QString sha1 = record.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString();
        if (!managed && record.value(QStringLiteral("system")).toString().isEmpty())
            continue;                           // an entry that needs a system is in no plain list or count (A11.6)
        if ((!bySystem || record.value(QStringLiteral("system")).toString() == system)
            && (!bySha1 || sha1s.contains(sha1))
            && (!byId || ids.contains(record.value(QStringLiteral("id")).toString()))
            && (place.isEmpty() || placeOf(record.value(QStringLiteral("id")).toString()) == place))
            taken->append(record);
    }
    return true;
}

void MockGameDataBackend::deleteEntries(quint64 call, const QStringList &ids)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("delete")}, {QStringLiteral("ids"), ids}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    if (m_fault.isEmpty() && (ids.isEmpty() || ids.size() > MaxIds))
        status = QStringLiteral("invalid-argument");
    QStringList removed;
    if (status == QLatin1String("ok")) {
        for (const QString &id : ids) {
            const auto gone = std::remove_if(m_records.begin(), m_records.end(), [&id](const QVariantMap &record) {
                return record.value(QStringLiteral("id")).toString() == id;
            });
            if (gone != m_records.end()) {
                m_records.erase(gone, m_records.end());
                removed.append(id);
            }
        }
        if (!removed.isEmpty())
            announceEntries(removed);
    }
    later([this, call, status, removed] { emit deleteFinished(call, status, removed); });
}

void MockGameDataBackend::countEntries(quint64 call, const QVariantMap &filter)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("count")}, {QStringLiteral("filter"), filter}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    quint64 entries = 0;
    quint64 bytes = 0;
    if (status == QLatin1String("ok")) {
        QList<QVariantMap> taken;
        if (takes(filter, &taken)) {
            entries = quint64(taken.size());
            for (const QVariantMap &record : taken)
                bytes += bytesOf(record);
        } else {
            status = QStringLiteral("invalid-argument");
        }
    }
    later([this, call, status, entries, bytes] { emit countFinished(call, status, entries, bytes); });
}

void MockGameDataBackend::listEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    list(call, filter, offset, limit, false);
}

void MockGameDataBackend::listManagedEntries(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit)
{
    list(call, filter, offset, limit, true);
}

void MockGameDataBackend::list(quint64 call, const QVariantMap &filter, quint32 offset, quint32 limit, bool managed)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("list")},
                               {QStringLiteral("filter"), filter},
                               {QStringLiteral("offset"), offset},
                               {QStringLiteral("limit"), limit},
                               {QStringLiteral("managed"), managed}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> page;
    if (status == QLatin1String("ok")) {
        QList<QVariantMap> taken;
        if (takes(filter, &taken, managed)) {
            // A page past the end is "ok" and empty.
            const qsizetype first = qMin<qsizetype>(offset, taken.size());
            page = taken.mid(first, qsizetype(qMin(limit, MaxPage)));
            for (QVariantMap &record : page) {
                const QString place = placeOf(record.value(QStringLiteral("id")).toString());
                record.insert(QStringLiteral("location"), place);
                if (targetStatus(place) == QLatin1String("unavailable"))
                    record.insert(QStringLiteral("available"), false);
            }
        } else {
            status = QStringLiteral("invalid-argument");
        }
    }
    later([this, call, status, page] { emit entriesFinished(call, status, page); });
}

void MockGameDataBackend::systemCounts(quint64 call)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("systems")}});
    const QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> systems;
    if (status == QLatin1String("ok")) {
        for (const auto &system : systemTable()) {
            quint32 entries = 0;
            quint64 bytes = 0;
            for (const QVariantMap &record : m_records) {
                if (record.value(QStringLiteral("system")).toString() == system.first) {
                    ++entries;
                    bytes += bytesOf(record);
                }
            }
            systems.append({{QStringLiteral("id"), system.first},
                            {QStringLiteral("name"), system.second},
                            {QStringLiteral("entries"), entries},
                            {QStringLiteral("bytes"), bytes}});
        }
    }
    later([this, call, status, systems] { emit systemCountsFinished(call, status, systems); });
}

void MockGameDataBackend::setScan(const QVariantMap &scan)
{
    m_scanSpec = scan;
}

void MockGameDataBackend::endScan()
{
    const QVariantMap spec = m_scanSpec.isEmpty() ? defaultScan() : m_scanSpec;
    // A scan that did not end "ok" serves no system, incomplete set or problem (the service's rule).
    const QString ended = spec.value(QStringLiteral("result")).toMap().value(QStringLiteral("status"), QStringLiteral("ok")).toString();
    const bool served = ended == QLatin1String("ok");
    m_scan.systems = served ? recordList(spec.value(QStringLiteral("systems"))) : QList<QVariantMap>();
    // A row a test gives without `duplicates` has none, and one without `room` needs its games' bytes.
    for (QVariantMap &system : m_scan.systems) {
        if (!system.contains(QStringLiteral("duplicates")))
            system.insert(QStringLiteral("duplicates"), 0u);
        if (!system.contains(QStringLiteral("room")))
            system.insert(QStringLiteral("room"), system.value(QStringLiteral("bytes")).toULongLong());
    }
    m_scan.incomplete = served ? recordList(spec.value(QStringLiteral("incomplete"))) : QList<QVariantMap>();
    m_scan.problems = served ? recordList(spec.value(QStringLiteral("problems"))) : QList<QVariantMap>();
    quint32 games = 0;
    quint64 bytes = 0;
    for (const QVariantMap &system : std::as_const(m_scan.systems)) {
        games += system.value(QStringLiteral("games")).toUInt();
        bytes += system.value(QStringLiteral("bytes")).toULongLong();
    }
    QVariantMap result{{QStringLiteral("state"), QStringLiteral("finished")},
                       {QStringLiteral("status"), QStringLiteral("ok")},
                       {QStringLiteral("reason"), QString()},
                       {QStringLiteral("files"), 0u},
                       {QStringLiteral("folders"), 0u},
                       {QStringLiteral("games"), games},
                       {QStringLiteral("bytes"), bytes},
                       {QStringLiteral("duplicates"), 0u},
                       {QStringLiteral("not_games"), 0u},
                       {QStringLiteral("incomplete"), 0u},
                       {QStringLiteral("problems"), 0u}};
    const QVariantMap given = spec.value(QStringLiteral("result")).toMap();
    for (auto it = given.cbegin(); it != given.cend(); ++it)
        result.insert(it.key(), it.value());
    m_scan.result = result;
    m_scan.running = false;
    const QString id = m_scan.id;
    QTimer::singleShot(0, this, [this, id] { emit scanFinished(id); });
}

void MockGameDataBackend::dropScan()
{
    if (!m_hasScan)
        return;
    if (m_scan.running) {
        const QString id = m_scan.id;
        QTimer::singleShot(0, this, [this, id] { emit scanFinished(id); });
    }
    m_hasScan = false;
    m_scan = HeldScan();
}

void MockGameDataBackend::finishScan()
{
    if (m_hasScan && m_scan.running)
        endScan();
}

void MockGameDataBackend::unplug(const QString &volume)
{
    if (!m_unplugged.contains(volume))
        m_unplugged.append(volume);
    if (m_hasScan && m_scan.volume == volume)
        dropScan();
}

void MockGameDataBackend::setImportAvailable(bool available)
{
    if (m_available == available)
        return;
    m_available = available;
    QTimer::singleShot(0, this, [this, available] { emit importAvailableChanged(available); });
}

void MockGameDataBackend::previewScan(quint64 call, const QString &volume)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("scan")}, {QStringLiteral("volume"), volume}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    if (status == QLatin1String("ok")) {
        if (volume.isEmpty() || volume.size() > 256)
            status = QStringLiteral("invalid-argument");
        else if (m_unplugged.contains(volume))
            status = QStringLiteral("not-found");
        else if (jobRunning())
            status = QStringLiteral("busy");
    }
    QString scan;
    if (status == QLatin1String("ok")) {
        dropScan(); // one scan is held: a new one replaces it
        scan = QStringLiteral("scan-%1").arg(++m_scans);
        m_hasScan = true;
        m_scan.id = scan;
        m_scan.volume = volume;
        if (!m_holdScan)
            endScan(); // its ScanFinished is posted before the reply below
    }
    later([this, call, status, scan] { emit previewScanFinished(call, status, scan); });
}

void MockGameDataBackend::previewResult(quint64 call, const QString &scan)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("scanResult")}, {QStringLiteral("scan"), scan}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QVariantMap result;
    QList<QVariantMap> systems;
    QList<QVariantMap> incomplete;
    QList<QVariantMap> problems;
    if (status == QLatin1String("ok")) {
        if (!m_hasScan || m_scan.id != scan) {
            status = QStringLiteral("not-found");
        } else if (m_scan.running) {
            // While running: the Scan record only, its counts 0.
            result = {{QStringLiteral("state"), QStringLiteral("running")}, {QStringLiteral("status"), QString()},
                      {QStringLiteral("reason"), QString()}};
            for (const char *key : {"files", "folders", "games", "duplicates", "not_games", "incomplete", "problems"})
                result.insert(QLatin1String(key), 0u);
            result.insert(QStringLiteral("bytes"), quint64(0));
        } else {
            result = m_scan.result;
            systems = m_scan.systems;
            incomplete = m_scan.incomplete;
            problems = m_scan.problems;
        }
    }
    later([this, call, status, result, systems, incomplete, problems] {
        emit previewResultFinished(call, status, result, systems, incomplete, problems);
    });
}

void MockGameDataBackend::cancelPreview(quint64 call, const QString &scan)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("cancelScan")}, {QStringLiteral("scan"), scan}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    if (status == QLatin1String("ok")) {
        if (m_hasScan && m_scan.id == scan)
            dropScan();
        else
            status = QStringLiteral("not-found");
    }
    later([this, call, status] { emit cancelPreviewFinished(call, status); });
}

bool MockGameDataBackend::jobRunning() const
{
    return std::any_of(m_jobs.cbegin(), m_jobs.cend(), [](const GameDataJob &job) {
        return job.record.value(QStringLiteral("state")).toString() == QLatin1String("running");
    });
}

QString MockGameDataBackend::importStatus(const QString &volume, const QString &owner, const QVariantMap &args) const
{
    if (owner.isEmpty())
        return QStringLiteral("not-allowed");
    if (!validProfileId(owner) || volume.isEmpty() || volume.size() > 256)
        return QStringLiteral("invalid-argument");
    for (auto it = args.cbegin(); it != args.cend(); ++it) {
        if (it.key() == QLatin1String("scan")) {
            if (it.value().metaType().id() != QMetaType::QString)
                return QStringLiteral("invalid-argument");
        } else if (it.key() == QLatin1String("systems")) {
            // `as` only: a QML array (av) is refused, as the service refuses it.
            if (it.value().metaType().id() != QMetaType::QStringList)
                return QStringLiteral("invalid-argument");
            QStringList systems = it.value().toStringList();
            if (systems.isEmpty() || systems.size() > systemTable().size() + 1
                || systems.removeDuplicates() != 0)
                return QStringLiteral("invalid-argument");
            for (const QString &system : systems) {
                const bool known = system.isEmpty() || std::any_of(systemTable().cbegin(), systemTable().cend(),
                    [&system](const QPair<QString, QString> &row) { return row.first == system; });
                if (!known)
                    return QStringLiteral("invalid-argument");
            }
        } else {
            return QStringLiteral("invalid-argument"); // `location` included
        }
    }
    if (args.contains(QStringLiteral("systems")) && !args.contains(QStringLiteral("scan")))
        return QStringLiteral("invalid-argument");
    if (m_unplugged.contains(volume))
        return QStringLiteral("not-found");
    if (args.contains(QStringLiteral("scan"))) {
        const QString scan = args.value(QStringLiteral("scan")).toString();
        if (!m_hasScan || m_scan.id != scan)
            return QStringLiteral("not-found");
        if (m_scan.volume != volume)
            return QStringLiteral("invalid-argument");
        if (m_scan.running || m_scan.result.value(QStringLiteral("status")).toString() != QLatin1String("ok"))
            return QStringLiteral("not-found");
    }
    if (jobRunning())
        return QStringLiteral("busy");
    return QStringLiteral("ok");
}

void MockGameDataBackend::importVolume(quint64 call, const QString &volume, const QString &owner, const QString &scan,
                                       const QStringList &systems)
{
    const auto built = gameDataImportArgs(scan, systems);
    if (!built) { // no scan or no group chosen: nothing reaches the service
        later([this, call] { emit importFinished(call, QStringLiteral("invalid-argument"), QString()); });
        return;
    }
    const QVariantMap args = *built;
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("import")},
                               {QStringLiteral("volume"), volume},
                               {QStringLiteral("owner"), owner},
                               {QStringLiteral("args"), args}});
    const QString status = m_fault.isEmpty() ? importStatus(volume, owner, args) : m_fault;
    QString job;
    if (status == QLatin1String("ok")) {
        // The games and bytes of the chosen groups (every group without `systems`) and what the scan
        // said of the rest; the scan is consumed.
        quint64 bytes = 0;
        JobCounts counts{0, m_scan.result.value(QStringLiteral("duplicates")).toUInt(),
                            m_scan.result.value(QStringLiteral("not_games")).toUInt(),
                            m_scan.result.value(QStringLiteral("problems")).toUInt(), 0};
        QList<QVariantMap> problems = m_scan.problems;
        for (quint32 n = 1; n <= counts.duplicates && problems.size() < MaxProblems; ++n) {
            const QString duplicate = QStringLiteral("duplicate");
            problems.append(problemRecord(QStringLiteral("copies/Mock Copy %1.sfc").arg(n), QString(), duplicate, duplicate));
        }
        const QStringList wanted = args.value(QStringLiteral("systems")).toStringList();
        for (const QVariantMap &group : std::as_const(m_scan.systems)) {
            if (!args.contains(QStringLiteral("systems")) || wanted.contains(group.value(QStringLiteral("system")).toString())) {
                bytes += group.value(QStringLiteral("bytes")).toULongLong();
                counts.added += group.value(QStringLiteral("games")).toUInt();
            }
        }
        counts.bytesAdded = bytes;
        if (args.contains(QStringLiteral("scan"))) {
            m_hasScan = false;
            m_scan = HeldScan();
        }
        job = QStringLiteral("job-%1").arg(++m_jobCount);
        const auto at = [&job, bytes](const QString &state, const QString &status, const QString &reason,
                                      const QString &phase, quint64 done, const JobCounts &counts = {}) {
            return jobRecord(job, RomImport, QStringLiteral("MOCK USB"), {QString(), Internal}, state, status, reason, phase, done, bytes, counts);
        };
        m_jobTarget.clear();
        m_steps.clear();
        if (m_jobFailure.isEmpty()) {
            // As the service tells one large file: its bytes grow while it is copied.
            for (const quint64 share : {0, 15, 60})
                m_steps.append({at(QStringLiteral("running"), QString(), QString(), QStringLiteral("copy"), bytes * share / 100), {}});
            m_steps.append({at(QStringLiteral("running"), QString(), QString(), QStringLiteral("add"), bytes), {}});
            m_steps.append({at(QStringLiteral("finished"), QStringLiteral("ok"), QString(), QStringLiteral("add"), bytes, counts), {}});
            m_jobProblems.insert(job, problems);
        } else {
            counts = {};
            if (m_jobFailure == QLatin1String("bad-archive")) {
                counts.problems = 1;
                m_jobProblems.insert(job, {problemRecord(QStringLiteral("zip/Broken.7z"), QString(),
                                                         QStringLiteral("damaged"), QStringLiteral("bad-archive"))});
            }
            m_steps.append({at(QStringLiteral("finished"), QStringLiteral("failed"), m_jobFailure, QStringLiteral("copy"),
                               bytes * 15 / 100, counts), {}});
        }
        startJob(owner, at(QStringLiteral("running"), QString(), QString(), QStringLiteral("scan"), 0),
                 [this, call, status, job] { emit importFinished(call, status, job); });
        return;
    }
    later([this, call, status] { emit importFinished(call, status, QString()); });
}

void MockGameDataBackend::startJob(const QString &owner, const QVariantMap &first, const std::function<void()> &reply)
{
    const GameDataJob started{owner, first};
    m_jobs.append(started);
    m_stepJob = started.id();
    m_placed.clear();
    // The first JobChanged: before the reply when it overtakes it, else after it; the steps
    // after it follow one per turn unless the job is held.
    const auto announce = [this, started] {
        emit jobChanged(started);
        if (!m_holdJob)
            QTimer::singleShot(0, this, [this] { nextStep(); });
    };
    if (m_jobOvertakes) {
        QTimer::singleShot(0, this, announce);
        later(reply);
    } else {
        later([reply, announce] {
            reply();
            announce();
        });
    }
}

QString MockGameDataBackend::targetStatus(const QString &location) const
{
    if (location == Internal)
        return QStringLiteral("ok");
    if (!validHex(location, 32))
        return QStringLiteral("invalid-argument");
    const auto drive = std::find_if(m_locations.cbegin(), m_locations.cend(),
                                    [&location](const DriveLocation &l) { return l.id == location; });
    if (drive == m_locations.cend())
        return QStringLiteral("not-found");
    if (!m_drives.contains(drive->volume))
        return QStringLiteral("unavailable");
    return m_drives.value(drive->volume).toString() == QLatin1String("read-only") ? QStringLiteral("read-only") : QStringLiteral("ok");
}

quint64 MockGameDataBackend::freeAt(const QString &location) const
{
    if (location == Internal)
        return m_free;
    if (targetStatus(location) != QLatin1String("ok"))
        return 0;
    const auto drive = std::find_if(m_locations.cbegin(), m_locations.cend(),
                                    [&location](const DriveLocation &l) { return l.id == location; });
    return m_driveFacts.value(drive->volume).value(QStringLiteral("free"), DriveFree).toULongLong();
}

MockGameDataBackend::MoveTally MockGameDataBackend::tallyOf(const QList<QVariantMap> &taken, const QString &location) const
{
    constexpr quint64 Block = 4096;
    MoveTally tally;
    for (const QVariantMap &record : taken) {
        const QString place = placeOf(record.value(QStringLiteral("id")).toString());
        if (place == location)
            continue;
        const QString source = targetStatus(place);     // its drive can be read and written to, or why not
        if (source == QLatin1String("read-only")) {
            ++tally.readOnly;
            tally.staying.append({record, QStringLiteral("drive-read-only")});
            continue;
        }
        if (source != QLatin1String("ok")) {
            ++tally.away;
            tally.staying.append({record, QStringLiteral("drive-gone")});
            continue;
        }
        tally.from = tally.entries == 0 || tally.from == place ? place : QString();
        ++tally.entries;
        tally.bytes += bytesOf(record);
        tally.need += (bytesOf(record) + Block - 1) / Block * Block + Block;
        tally.going.append(record);
    }
    return tally;
}

void MockGameDataBackend::countMove(quint64 call, const QVariantMap &filter, const QString &location)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("countMove")},
                               {QStringLiteral("filter"), filter},
                               {QStringLiteral("location"), location}});
    QList<QVariantMap> taken;
    QString status = m_fault;
    if (status.isEmpty())
        status = takes(filter, &taken, true) ? targetStatus(location) : QStringLiteral("invalid-argument");
    const MoveTally t = status == QLatin1String("ok") ? tallyOf(taken, location) : MoveTally();
    const QVariantMap count = gameDataMoveCount(t.entries, t.bytes, t.need, t.away, t.readOnly, t.from);
    later([this, call, status, count] { emit countMoveFinished(call, status, count); });
}

QString MockGameDataBackend::moveStatus(const MoveTally &tally, const QString &location) const
{
    if (jobRunning())
        return QStringLiteral("busy");
    if (tally.entries == 0)
        return tally.staying.isEmpty() ? QStringLiteral("ok") : QStringLiteral("unavailable");
    const auto isOpen = [this](const QVariantMap &r) { return m_open.contains(r.value(QStringLiteral("id")).toString()); };
    // One that stays because of its drive counts too, as in the service.
    if (std::any_of(tally.going.cbegin(), tally.going.cend(), isOpen)
        || std::any_of(tally.staying.cbegin(), tally.staying.cend(), [&isOpen](const auto &s) { return isOpen(s.first); }))
        return QStringLiteral("in-use");
    return tally.need > freeAt(location) ? QStringLiteral("no-space") : QStringLiteral("ok");
}

void MockGameDataBackend::move(quint64 call, const QVariantMap &filter, const QString &location, const QString &owner)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("move")},
                               {QStringLiteral("filter"), filter},
                               {QStringLiteral("location"), location},
                               {QStringLiteral("owner"), owner}});
    // An empty owner is said before anything, a malformed filter before what the target is.
    QString status = m_fault;
    MoveTally tally;
    if (status.isEmpty()) {
        QList<QVariantMap> taken;
        if (owner.isEmpty())
            status = QStringLiteral("not-allowed");
        else if (!validProfileId(owner) || !takes(filter, &taken, true))
            status = QStringLiteral("invalid-argument");
        else
            status = targetStatus(location);
        if (status == QLatin1String("ok")) {
            tally = tallyOf(taken, location);
            status = moveStatus(tally, location);
        }
    }
    QString job;
    if (status == QLatin1String("ok")) {
        // As the service: a game that has no room any more is refused, and smaller ones after it still go.
        const quint64 bytes = tally.bytes;
        quint64 room = m_leftDuringMove > 0 ? m_leftDuringMove : freeAt(location);
        QStringList going;
        QList<QVariantMap> problems;
        JobCounts counts;
        const auto refuse = [&counts, &problems](const QVariantMap &record, const QString &code) {
            const QVariantMap first = record.value(QStringLiteral("members")).toList().value(0).toMap();
            if (++counts.problems <= MaxProblems)
                problems.append(problemRecord(first.value(QStringLiteral("name")).toString(), QString(), code, code));
        };
        for (const auto &[record, code] : std::as_const(tally.staying))
            refuse(record, code);
        for (const QVariantMap &record : std::as_const(tally.going)) {
            const quint64 size = bytesOf(record);
            if (size <= room) {
                room -= size;
                going.append(record.value(QStringLiteral("id")).toString());
                counts.bytesMoved += size;
            } else {
                refuse(record, QStringLiteral("no-space"));
            }
        }
        const QList<QVariantMap> more = recordList(m_move.value(QStringLiteral("problems")));
        counts.problems += m_move.value(QStringLiteral("total"), more.size()).toUInt();
        problems = (problems + more).mid(0, MaxProblems);
        if (tally.entries > 0) {
            counts.moved = quint32(going.size());
            job = QStringLiteral("job-%1").arg(++m_jobCount);
            const auto target = std::find_if(m_locations.cbegin(), m_locations.cend(),
                                             [&location](const DriveLocation &l) { return l.id == location; });
            const QString title = target == m_locations.cend() ? QString() : nameOf(*target);
            const auto at = [&job, &title, route = JobRoute{tally.from, location}, bytes](const QString &state, const QString &status, const QString &reason,
                                                  quint64 done, const JobCounts &counts = {}) {
                return jobRecord(job, RomMove, title, route, state, status, reason, QStringLiteral("copy"), done, bytes, counts);
            };
            const QString running = QStringLiteral("running");
            const QString finished = QStringLiteral("finished");
            m_steps.clear();
            if (m_jobFailure.isEmpty()) {
                // Two batches: the first half of the games is at the target before the rest is copied.
                const QStringList firstBatch = going.mid(0, (going.size() + 1) / 2);
                m_steps.append({at(running, QString(), QString(), bytes * 15 / 100), {}});
                m_steps.append({at(running, QString(), QString(), bytes * 60 / 100), firstBatch});
                m_steps.append({at(finished, QStringLiteral("ok"), QString(), bytes, counts), going.mid(firstBatch.size())});
                m_jobProblems.insert(job, problems);
            } else {
                const QStringList there = going.mid(0, m_move.value(QStringLiteral("moved")).toInt());
                JobCounts failed;
                failed.problems = quint32(more.size());
                failed.moved = quint32(there.size());
                m_steps.append({at(finished, QStringLiteral("failed"), m_jobFailure, bytes * 15 / 100, failed), there});
                m_jobProblems.insert(job, more);
            }
            m_jobTarget = location;
            startJob(owner, at(running, QString(), QString(), 0),
                     [this, call, status, job] { emit moveFinished(call, status, job); });
            return;
        }
    }
    later([this, call, status] { emit moveFinished(call, status, QString()); });
}

void MockGameDataBackend::endJob(GameDataJob &job, const QString &status, const QString &reason)
{
    JobCounts counts;
    if (job.id() == m_stepJob) {
        const bool isCheck = job.record.value(QStringLiteral("kind")).toString() == RomCheck;
        (isCheck ? counts.added : counts.moved) = quint32(m_placed.size());
        for (const QVariantMap &record : std::as_const(m_records)) {
            if (m_placed.contains(record.value(QStringLiteral("id")).toString()))
                (isCheck ? counts.bytesAdded : counts.bytesMoved) += bytesOf(record);
        }
        m_steps.clear();
        m_stepJob.clear();
    }
    job.record = endedAsItWas(job.record, status, reason, counts);
    m_jobProblems.remove(job.id());
}

void MockGameDataBackend::nextStep()
{
    if (m_steps.isEmpty())
        return;
    const auto job = std::find_if(m_jobs.begin(), m_jobs.end(), [this](const GameDataJob &j) { return j.id() == m_stepJob; });
    if (job == m_jobs.end())
        return;
    if (!m_jobTarget.isEmpty() && targetIsLost()) {
        endJob(*job, QStringLiteral("failed"), QStringLiteral("drive-gone"));
    } else {
        const JobStep step = m_steps.takeFirst();
        for (const QString &id : step.placed) {
            fileLeft(id);
            if (m_jobTarget == Internal)
                m_places.remove(id);
            else
                m_places.insert(id, m_jobTarget);
        }
        m_placed += step.placed;
        job->record = step.record;
        if (!step.placed.isEmpty())
            announceEntries({}, step.placed);
    }
    emit jobChanged(GameDataJob(*job));
    if (!m_holdJob && !m_steps.isEmpty())
        QTimer::singleShot(0, this, [this] { nextStep(); });
}

void MockGameDataBackend::fileLeft(const QString &id)
{
    for (QList<QVariantMap> &left : m_left) {
        const auto it = std::find_if(left.begin(), left.end(),
                                     [&id](const QVariantMap &r) { return r.value(QStringLiteral("id")).toString() == id; });
        if (it != left.end()) {
            m_records.append(*it);
            left.erase(it);
            sortLikeTheService(m_records);
            return;
        }
    }
}

bool MockGameDataBackend::targetIsLost() const
{
    return m_jobTarget != Internal && std::none_of(m_locations.cbegin(), m_locations.cend(), [this](const DriveLocation &l) {
        return l.id == m_jobTarget && m_drives.contains(l.volume);
    });
}

void MockGameDataBackend::stepJob()
{
    nextStep();
}

void MockGameDataBackend::listJobs(quint64 call)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("listJobs")}});
    const QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<GameDataJob> jobs;
    if (status == QLatin1String("ok"))
        jobs = m_jobs;
    later([this, call, status, jobs] { emit jobsListed(call, status, jobs); });
}

void MockGameDataBackend::jobProblems(quint64 call, const QString &job)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("jobProblems")}, {QStringLiteral("job"), job}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> problems;
    if (status == QLatin1String("ok")) {
        const auto it = std::find_if(m_jobs.cbegin(), m_jobs.cend(), [&job](const GameDataJob &j) { return j.id() == job; });
        if (it == m_jobs.cend())
            status = QStringLiteral("not-found");
        else if (it->record.value(QStringLiteral("state")).toString() == QLatin1String("finished"))
            problems = m_jobProblems.value(job); // empty while it runs
    }
    later([this, call, status, problems] { emit jobProblemsFinished(call, status, problems); });
}

void MockGameDataBackend::cancelJob(quint64 call, const QString &job, const QString &profile, bool admin)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("cancelJob")},
                               {QStringLiteral("job"), job},
                               {QStringLiteral("profile"), profile},
                               {QStringLiteral("admin"), admin}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    if (status == QLatin1String("ok")) {
        auto it = std::find_if(m_jobs.begin(), m_jobs.end(), [&job](const GameDataJob &j) { return j.id() == job; });
        if (!validProfileId(profile))
            status = QStringLiteral("not-allowed");
        else if (it == m_jobs.end())
            status = QStringLiteral("not-found");
        else if (!admin && it->owner != profile)
            status = QStringLiteral("not-allowed");
        else if (it->record.value(QStringLiteral("state")).toString() == QLatin1String("running")
                 && it->record.value(QStringLiteral("phase")).toString() != QLatin1String("add")) {
            // While the drive is read or copied from it ends "cancelled" at once; in "add" it ends as it would.
            endJob(*it, QStringLiteral("cancelled"), QString());
            const GameDataJob ended = *it;
            QTimer::singleShot(0, this, [this, ended] { emit jobChanged(ended); });
        }
    }
    later([this, call, status] { emit cancelJobFinished(call, status); });
}

void MockGameDataBackend::importAvailable(quint64 call)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("importAvailable")}});
    const QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    const bool available = status == QLatin1String("ok") && m_available;
    later([this, call, status, available] { emit importAvailableFinished(call, status, available); });
}

void MockGameDataBackend::listLocations(quint64 call)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("locations")}});
    const QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> locations;
    if (status == QLatin1String("ok")) {
        // What is at each location: its entries, those that need a system and the bytes.
        struct Held
        {
            quint32 entries = 0;
            quint32 needsSystem = 0;
            quint64 bytes = 0;
        };
        QHash<QString, Held> held;
        for (const QVariantMap &record : std::as_const(m_records)) {
            Held &at = held[placeOf(record.value(QStringLiteral("id")).toString())];
            at.bytes += bytesOf(record);
            ++(record.value(QStringLiteral("system")).toString().isEmpty() ? at.needsSystem : at.entries);
        }
        const Held inside = held.value(Internal);
        locations.append({{QStringLiteral("id"), QStringLiteral("internal")},
                          {QStringLiteral("name"), QString()},
                          {QStringLiteral("kind"), QStringLiteral("internal")},
                          {QStringLiteral("present"), true},
                          {QStringLiteral("read_only"), false},
                          {QStringLiteral("entries"), inside.entries},
                          {QStringLiteral("needs_system"), inside.needsSystem},
                          {QStringLiteral("bytes"), inside.bytes},
                          {QStringLiteral("size"), quint64(0)},
                          {QStringLiteral("free"), m_free}});
        for (const DriveLocation &location : std::as_const(m_locations)) {
            const QVariantMap facts = m_driveFacts.value(location.volume);
            Held there = held.value(location.id);
            there.entries = facts.value(QStringLiteral("entries"), there.entries).toUInt();
            there.bytes = facts.value(QStringLiteral("bytes"), there.bytes).toULongLong();
            const bool present = m_drives.contains(location.volume);
            const bool readOnly = m_drives.value(location.volume).toString() == QLatin1String("read-only");
            locations.append({{QStringLiteral("id"), location.id},
                              {QStringLiteral("name"), nameOf(location)},
                              {QStringLiteral("kind"), QStringLiteral("drive")},
                              {QStringLiteral("present"), present},
                              {QStringLiteral("read_only"), readOnly},
                              {QStringLiteral("entries"), there.entries},
                              {QStringLiteral("needs_system"), there.needsSystem},
                              {QStringLiteral("bytes"), there.bytes},
                              {QStringLiteral("size"), facts.value(QStringLiteral("size"), MockDriveSize).toULongLong()},
                              {QStringLiteral("free"), freeAt(location.id)}});
        }
    }
    later([this, call, status, locations] { emit locationsFinished(call, status, locations); });
}

void MockGameDataBackend::setDrives(const QVariantMap &drives)
{
    const QVariantMap before = std::exchange(m_drives, drives);
    const bool changed = std::any_of(m_locations.cbegin(), m_locations.cend(), [&](const DriveLocation &l) {
        return before.value(l.volume) != drives.value(l.volume);
    });
    if (changed)
        announceLocations();
}

void MockGameDataBackend::swapDrive(const QString &volume)
{
    const QString elsewhere = volume + QStringLiteral("-away");
    for (DriveLocation &location : m_locations) {
        if (location.volume == volume)
            location.volume = elsewhere;
    }
    m_driveFacts.insert(elsewhere, m_driveFacts.take(volume));
    m_left.insert(elsewhere, m_left.take(volume));
    m_drives.insert(volume, QStringLiteral("free"));
    announceLocations();
}

void MockGameDataBackend::announceLocations()
{
    QTimer::singleShot(0, this, [this] { emit locationsChanged(); });
}

void MockGameDataBackend::announceEntries(const QStringList &removed, const QStringList &changed)
{
    QTimer::singleShot(0, this, [this, removed, changed] { heardEntriesChanged({}, removed, changed, {}); });
}

QString MockGameDataBackend::nameOf(const DriveLocation &location) const
{
    return m_driveFacts.value(location.volume).value(QStringLiteral("name"), QStringLiteral("Mock drive")).toString();
}

const MockGameDataBackend::DriveLocation *MockGameDataBackend::locationOn(const QString &volume) const
{
    const auto it = std::find_if(m_locations.cbegin(), m_locations.cend(),
                                 [&volume](const DriveLocation &l) { return l.volume == volume; });
    return it == m_locations.cend() ? nullptr : &*it;
}

void MockGameDataBackend::locationDrives(quint64 call)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("locationDrives")}});
    const QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> drives;
    if (status == QLatin1String("ok")) {
        static const QStringList states = {QStringLiteral("read-only"), QStringLiteral("unsupported"), QStringLiteral("twin")};
        for (auto it = m_drives.cbegin(); it != m_drives.cend(); ++it) {
            const DriveLocation *location = locationOn(it.key());
            const QString kind = it.value().toString();
            const QString state = location ? QStringLiteral("added")
                                           : states.contains(kind) ? kind : QStringLiteral("free");
            drives.append({{QStringLiteral("volume"), it.key()},
                           {QStringLiteral("location"), location ? location->id : QString()},
                           {QStringLiteral("state"), state}});
        }
    }
    later([this, call, status, drives] { emit locationDrivesFinished(call, status, drives); });
}

QString MockGameDataBackend::addStatus(const QString &volume, const QString &owner) const
{
    if (owner.isEmpty())
        return QStringLiteral("not-allowed");
    if (!validProfileId(owner) || volume.isEmpty() || volume.size() > 256)
        return QStringLiteral("invalid-argument");
    if (jobRunning())
        return QStringLiteral("busy");
    if (!m_drives.contains(volume))
        return QStringLiteral("not-found");
    if (locationOn(volume))
        return QStringLiteral("ok");
    const QString kind = m_drives.value(volume).toString();
    if (kind != QLatin1String("free"))
        return kind;
    return m_locations.size() >= 16 ? QStringLiteral("limit-reached") : QStringLiteral("ok");
}

void MockGameDataBackend::addLocation(quint64 call, const QString &volume, const QString &owner)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("addLocation")},
                               {QStringLiteral("volume"), volume},
                               {QStringLiteral("owner"), owner}});
    const QString status = m_fault.isEmpty() ? addStatus(volume, owner) : m_fault;
    QString location;
    if (status == QLatin1String("ok")) {
        if (!locationOn(volume)) {
            m_locations.append({QStringLiteral("%1").arg(++m_locationCount, 32, 16, QLatin1Char('d')), volume});
            announceLocations();
        }
        location = locationOn(volume)->id;
        if (!m_left.value(volume).isEmpty() || !m_check.isEmpty()) {
            startCheck(call, *locationOn(volume), owner);
            return;
        }
    }
    later([this, call, status, location] { emit addLocationFinished(call, status, location, QString()); });
}

void MockGameDataBackend::startCheck(quint64 call, const DriveLocation &location, const QString &owner)
{
    JobCounts counts;
    QStringList ids;
    for (const QVariantMap &record : m_left.value(location.volume)) {
        ids.append(record.value(QStringLiteral("id")).toString());
        counts.bytesAdded += bytesOf(record);
    }
    const QList<QVariantMap> problems = recordList(m_check.value(QStringLiteral("problems")));
    counts.added = quint32(ids.size()) + m_check.value(QStringLiteral("added")).toUInt();
    counts.bytesAdded += m_check.value(QStringLiteral("bytes")).toULongLong();
    counts.duplicates = m_check.value(QStringLiteral("duplicates")).toUInt();
    const auto isDuplicate = [](const QVariantMap &p) { return p.value(QStringLiteral("code")).toString() == QLatin1String("duplicate"); };
    counts.problems = m_check.value(QStringLiteral("total"), problems.size() - std::count_if(problems.cbegin(), problems.cend(), isDuplicate)).toUInt();
    // The files that are refused are read too, so there is always something to read.
    const quint64 bytes = std::max<quint64>(counts.bytesAdded, MiB);
    const QString job = QStringLiteral("job-%1").arg(++m_jobCount);
    const auto at = [&](const QString &state, const QString &status, const QString &reason, quint64 done,
                        const JobCounts &counts = {}) {
        return jobRecord(job, RomCheck, nameOf(location), {QString(), location.id}, state, status, reason,
                         QStringLiteral("scan"), done, bytes, counts);
    };
    const QString running = QStringLiteral("running");
    const QString finished = QStringLiteral("finished");
    m_steps.clear();
    if (m_jobFailure.isEmpty()) {
        // Two batches, as a move's.
        const QStringList firstBatch = ids.mid(0, (ids.size() + 1) / 2);
        m_steps.append({at(running, QString(), QString(), bytes * 60 / 100), firstBatch});
        m_steps.append({at(finished, QStringLiteral("ok"), QString(), bytes, counts), ids.mid(firstBatch.size())});
        m_jobProblems.insert(job, problems.mid(0, MaxProblems));
    } else {
        m_steps.append({at(finished, QStringLiteral("failed"), m_jobFailure, bytes * 15 / 100), {}});
    }
    m_jobTarget = location.id;
    startJob(owner, at(running, QString(), QString(), 0), [this, call, id = location.id, job] {
        emit addLocationFinished(call, QStringLiteral("ok"), id, job);
    });
}

void MockGameDataBackend::removeLocation(quint64 call, const QString &location)
{
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("removeLocation")},
                               {QStringLiteral("location"), location}});
    static const QRegularExpression locationId(QRegularExpression::anchoredPattern(QStringLiteral("[0-9a-f]{32}")));
    QString status = m_fault;
    if (status.isEmpty()) {
        if (!locationId.match(location).hasMatch())
            status = QStringLiteral("invalid-argument"); // "internal" included
        else if (jobRunning())
            status = QStringLiteral("busy");
        else if (std::none_of(m_locations.cbegin(), m_locations.cend(),
                              [&location](const DriveLocation &l) { return l.id == location; }))
            status = QStringLiteral("not-found");
        else
            status = QStringLiteral("ok");
        if (status == QLatin1String("ok")) {
            const auto it = std::find_if(m_locations.cbegin(), m_locations.cend(),
                                         [&location](const DriveLocation &l) { return l.id == location; });
            // Its games leave the list with it, and stay on the drive.
            QList<QVariantMap> &left = m_left[it->volume];
            QStringList removed;
            m_records.removeIf([this, &location, &left, &removed](const QVariantMap &record) {
                const bool isThere = placeOf(record.value(QStringLiteral("id")).toString()) == location;
                if (isThere) {
                    left.append(record);
                    removed.append(record.value(QStringLiteral("id")).toString());
                }
                return isThere;
            });
            m_locations.erase(it);
            m_places.removeIf([&location](const auto &at) { return at.value() == location; });
            announceEntries(removed);
            announceLocations();
        }
    }
    later([this, call, status] { emit removeLocationFinished(call, status); });
}

void MockGameDataBackend::restart()
{
    endOwner();
    QTimer::singleShot(0, this, [this] {
        emit serviceLost();
        emit serviceStarted();
    });
}

void MockGameDataBackend::loseService()
{
    endOwner();
    emit serviceLost();
}

void MockGameDataBackend::endOwner()
{
    m_hasScan = false;
    m_scan = HeldScan();
    for (GameDataJob &job : m_jobs) {
        if (job.record.value(QStringLiteral("state")).toString() == QLatin1String("running"))
            endJob(job, QStringLiteral("failed"), QStringLiteral("interrupted"));
    }
}
