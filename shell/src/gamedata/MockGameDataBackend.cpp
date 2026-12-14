#include "MockGameDataBackend.h"

#include <QPair>
#include <QTimer>

#include <algorithm>

namespace {
constexpr qsizetype MaxIds = 500; // GameData1: 1 to 500 ids
constexpr quint32 MaxPage = 500;  // ListEntries caps `limit`
constexpr quint64 MiB = 1024 * 1024;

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
                       {QStringLiteral("members"), members},
                       {QStringLiteral("discs"), quint32(discs)},
                       {QStringLiteral("available"), available},
                       {QStringLiteral("identified"), identified},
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

bool MockGameDataBackend::takes(const QVariantMap &filter, QList<QVariantMap> *taken) const
{
    QString system;
    QStringList sha1s;
    QStringList ids;
    bool bySystem = false;
    bool bySha1 = false;
    bool byId = false;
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
        } else {
            return false;
        }
    }
    for (const QVariantMap &record : m_records) {
        const QString sha1 = record.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString();
        if ((!bySystem || record.value(QStringLiteral("system")).toString() == system)
            && (!bySha1 || sha1s.contains(sha1))
            && (!byId || ids.contains(record.value(QStringLiteral("id")).toString())))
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
    m_calls.append(QVariantMap{{QStringLiteral("op"), QStringLiteral("list")},
                               {QStringLiteral("filter"), filter},
                               {QStringLiteral("offset"), offset},
                               {QStringLiteral("limit"), limit}});
    QString status = m_fault.isEmpty() ? QStringLiteral("ok") : m_fault;
    QList<QVariantMap> page;
    if (status == QLatin1String("ok")) {
        QList<QVariantMap> taken;
        if (takes(filter, &taken)) {
            // A page past the end is "ok" and empty.
            const qsizetype first = qMin<qsizetype>(offset, taken.size());
            page = taken.mid(first, qsizetype(qMin(limit, MaxPage)));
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
