#include "MockRomsManageBackend.h"
#include "DoorFile.h"

#include <QBuffer>
#include <QImage>
#include <QPainter>
#include <QRegularExpression>
#include <QTimer>

#include <algorithm>
#include <utility>
#include <tuple>

using namespace ruya::platform1;

namespace {

// The service's limits (services/ruya-platform/src/limits.rs) that its answers depend on.
constexpr int MaxPage = 500;       // a page, a filter's ids, Delete's and SetSystem's ids, EntriesChanged's ids
constexpr int MaxCandidates = 50;
constexpr int MaxQuery = 256;      // Candidates' query, FixMatch's title (bytes)
constexpr int MaxJobId = 64;
constexpr int MaxSetting = 64;
constexpr int MaxArtIds = 32;      // OpenArt's ids

const QString Ok = QStringLiteral("ok");
const QString NotAllowed = QStringLiteral("not-allowed");
const QString InvalidArgument = QStringLiteral("invalid-argument");
const QString NotFound = QStringLiteral("not-found");
const QString Busy = QStringLiteral("busy");
const QString Internal = QStringLiteral("internal");
const QString Absent = QStringLiteral("absent");
const QString DriveLocation = QStringLiteral("d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0");   // the location AddLocation makes, and "drive-location" when it names none

// Whether the request `action` may end with `status` (roms_manage.rs ends_with; Platform1.xml, ManageResponse).
bool endsWith(const QString &action, const QString &status)
{
    static const QStringList common{Ok, QStringLiteral("cancelled"), NotAllowed, Busy, QStringLiteral("failed")};
    const auto is = [&action](const char *name) { return action == QLatin1String(name); };
    if (status == InvalidArgument || status == NotFound)
        return !is("add-location");
    if (status == QLatin1String("unavailable"))
        return is("play") || is("delete") || is("move");
    if (status == QLatin1String("no-app"))
        return is("play");
    if (status == QLatin1String("read-only"))
        return is("move");
    return common.contains(status);
}

bool isEntryId(const QVariant &v)
{
    static const QRegularExpression re(QStringLiteral("^[0-9a-f]{32}$"));
    return v.metaType().id() == QMetaType::QString && re.match(v.toString()).hasMatch();
}

// A string argument within `maxBytes` and without control characters (the door's arg()).
bool isPlainText(const QVariant &v, int maxBytes)
{
    if (v.metaType().id() != QMetaType::QString)
        return false;
    const QString s = v.toString();
    if (s.toUtf8().size() > maxBytes)
        return false;
    return std::none_of(s.cbegin(), s.cend(), [](QChar c) { return c.category() == QChar::Other_Control; });
}

// 1 to 500 distinct entry ids (a set is one id).
bool isEntryIds(const QVariant &v)
{
    if (v.metaType().id() != QMetaType::QStringList)
        return false;
    const QStringList ids = v.toStringList();
    if (ids.isEmpty() || ids.size() > MaxPage || QSet<QString>(ids.cbegin(), ids.cend()).size() != ids.size())
        return false;
    return std::all_of(ids.cbegin(), ids.cend(), [](const QString &id) { return isEntryId(id); });
}

bool isLocation(const QVariant &v)
{
    return (v.metaType().id() == QMetaType::QString && v.toString() == Internal) || isEntryId(v);
}

QString hexId(quint64 n)
{
    return QStringLiteral("%1").arg(n, 32, 16, QLatin1Char('0'));
}

QVariantMap fileMember(const QString &name, qulonglong size, const QString &sha1)
{
    return {{QStringLiteral("name"), name}, {QStringLiteral("size"), size},
            {QStringLiteral("hashes"), QVariantMap{{QStringLiteral("sha1"), sha1}}}};
}

QVariantMap romEntry(const QString &id, const QString &title, const QString &system, const QString &region,
                     const QVariantList &members, uint discs, const QString &sha1, const QString &match)
{
    QVariantMap e{{QStringLiteral("id"), id},
                  {QStringLiteral("title"), title},
                  {QStringLiteral("system"), system},
                  {QStringLiteral("hashes"), QVariantMap{{QStringLiteral("sha1"), sha1}}},
                  {QStringLiteral("header"), 0u},
                  {QStringLiteral("members"), members},
                  {QStringLiteral("discs"), discs},
                  {QStringLiteral("available"), true},
                  {QStringLiteral("location"), Internal},
                  {QStringLiteral("identified"), !match.isEmpty()},
                  {QStringLiteral("art"), QString()},
                  {QStringLiteral("match"), match},
                  {QStringLiteral("added"), qulonglong(1764547200)},
                  {QStringLiteral("missing"), QStringList()}};
    if (!region.isEmpty())
        e.insert(QStringLiteral("region"), region);
    return e;
}

QVariantMap row(const QString &match, const QString &title, const QString &system, const QString &region)
{
    return {{QStringLiteral("match"), match}, {QStringLiteral("title"), title}, {QStringLiteral("system"), system},
            {QStringLiteral("region"), region}};
}

QString sha(char c)
{
    return QString(40, QLatin1Char(c));
}

// The collection's order: system, then title, then id.
bool collectionOrder(const QVariantMap &a, const QVariantMap &b)
{
    const auto key = [](const QVariantMap &e) {
        return std::make_tuple(e.value(QStringLiteral("system")).toString(), e.value(QStringLiteral("title")).toString(),
                               e.value(QStringLiteral("id")).toString());
    };
    return key(a) < key(b);
}

// An entry's members by their sha1s, sorted: two entries with the same ones are the same game.
QStringList memberSha1s(const QVariantMap &e)
{
    QStringList sha1s;
    for (const QVariant &m : e.value(QStringLiteral("members")).toList())
        sha1s.append(m.toMap().value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString());
    sha1s.sort();
    return sha1s;
}

// A file OpenArt gave: `openFiles` counts it until it is closed. No picture is made before it is read.
class MockArtFile final : public DoorFile
{
public:
    MockArtFile(const QString &name, const QString &kind, std::shared_ptr<std::atomic_int> openFiles)
        : m_name(name)
        , m_kind(kind)
        , m_openFiles(std::move(openFiles))
    {
        ++*m_openFiles;
    }
    ~MockArtFile() override { --*m_openFiles; }

    QByteArray read(qint64 most) override
    {
        if (m_kind == QLatin1String("broken"))
            return QByteArrayLiteral("no picture");
        // "300x200": a cover of that shape.
        const QStringList sides = m_kind.split(QLatin1Char('x'));
        const QSize shape = sides.size() == 2 ? QSize(sides[0].toInt(), sides[1].toInt()) : QSize();
        QImage image(m_kind == QLatin1String("huge") ? QSize(1025, 8) : shape.isEmpty() ? QSize(200, 300) : shape, QImage::Format_RGB32);
        const int hue = int(qHash(m_name) % 360);
        image.fill(QColor::fromHsv(hue, 160, 200));
        // A plate in the middle, a tenth from each edge: what a card crops can be seen.
        const int dx = image.width() / 10, dy = image.height() / 10;
        QPainter(&image).fillRect(image.rect().adjusted(dx, dy, -dx, -dy), QColor::fromHsv(hue, 190, 120));
        QByteArray bytes;
        QBuffer buffer(&bytes);
        buffer.open(QIODevice::WriteOnly);
        image.save(&buffer, "PNG");
        return bytes.left(most);
    }
    QByteArray format() const override { return QByteArrayLiteral("png"); }

private:
    const QString m_name;
    const QString m_kind;
    const std::shared_ptr<std::atomic_int> m_openFiles;
};

bool isAdminOnly(const QString &member)
{
    return member == QLatin1String("FixMatch") || member == QLatin1String("SetSystem") || member == QLatin1String("Delete")
        || member == QLatin1String("SetSetting") || member == QLatin1String("DeleteArtwork") || member == QLatin1String("Move")
        || member == QLatin1String("AddLocation") || member == QLatin1String("RemoveLocation");
}

} // namespace

MockRomsManageBackend::MockRomsManageBackend(MockDoorConnection *connection, QObject *parent)
    : MockManagerDoor(RomsManageInterface, connection, parent)
{
    reset();
}

void MockRomsManageBackend::reset()
{
    m_role = QStringLiteral("admin");
    resetDoor();
    m_kept.clear();
    m_systems = {{QStringLiteral("nes"), QStringLiteral("Nintendo Entertainment System")},
                 {QStringLiteral("megadrive"), QStringLiteral("Mega Drive")},
                 {QStringLiteral("psx"), QStringLiteral("PlayStation")}};
    m_apps.clear();
    // A single file, a three-file one, a multi-disc m3u set (one entry: its descriptor first, the
    // primary is the first disc's data track), an unidentified dump and one that needs a system.
    m_entries = {
        romEntry(QStringLiteral("a1000000000000000000000000000001"), QStringLiteral("Alpha Quest"), QStringLiteral("nes"),
                 QStringLiteral("Europe"), {fileMember(QStringLiteral("Alpha Quest (Europe).nes"), 40976, sha('a'))}, 1, sha('a'),
                 sha('a')),
        romEntry(QStringLiteral("b2000000000000000000000000000002"), QStringLiteral("Beta Racer"), QStringLiteral("megadrive"),
                 QStringLiteral("USA"), {fileMember(QStringLiteral("Beta Racer (USA).md"), 1048576, sha('b'))}, 1, sha('b'),
                 sha('b')),
        romEntry(QStringLiteral("c3000000000000000000000000000003"), QStringLiteral("Gamma Saga"), QStringLiteral("psx"),
                 QStringLiteral("Japan"),
                 {fileMember(QStringLiteral("Gamma Saga.m3u"), 64, sha('1')), fileMember(QStringLiteral("Gamma Saga (Disc 1).cue"), 120, sha('2')),
                  fileMember(QStringLiteral("Gamma Saga (Disc 1).bin"), 700000000, sha('c')),
                  fileMember(QStringLiteral("Gamma Saga (Disc 2).cue"), 120, sha('3')),
                  fileMember(QStringLiteral("Gamma Saga (Disc 2).bin"), 690000000, sha('4'))},
                 2, sha('c'), sha('c')),
        romEntry(QStringLiteral("d4000000000000000000000000000004"), QStringLiteral("unknown-dump"), QStringLiteral("nes"), QString(),
                 {fileMember(QStringLiteral("unknown-dump.nes"), 24592, sha('d'))}, 1, sha('d'), QString()),
        romEntry(QStringLiteral("e5000000000000000000000000000005"), QStringLiteral("mystery"), QString(), QString(),
                 {fileMember(QStringLiteral("mystery.bin"), 2048, sha('e'))}, 1, sha('e'), QString()),
    };
    m_ownTitles.clear();
    m_rows = {row(sha('a'), QStringLiteral("Alpha Quest"), QStringLiteral("nes"), QStringLiteral("Europe")),
              row(sha('f'), QStringLiteral("Alpha Quest II"), QStringLiteral("nes"), QStringLiteral("Europe")),
              row(sha('9'), QStringLiteral("Delta Dungeon"), QStringLiteral("nes"), QStringLiteral("USA")),
              row(sha('b'), QStringLiteral("Beta Racer"), QStringLiteral("megadrive"), QStringLiteral("USA")),
              row(sha('c'), QStringLiteral("Gamma Saga"), QStringLiteral("psx"), QStringLiteral("Japan"))};
    m_settings = {{QStringLiteral("artwork"), true}};
    m_jobs.clear();
    m_moves.clear();
    m_importAvailable = false;
    m_drives.clear();
    m_open = Request();
    m_replied.clear();
    m_outbox.clear();
    m_nextId = 0;
    m_art.clear();
    m_artCalls.clear();
}

void MockRomsManageBackend::clear()
{
    QStringList removed;
    for (const QVariantMap &e : std::as_const(m_entries))
        removed.append(e.value(QStringLiteral("id")).toString());
    m_entries.clear();
    m_ownTitles.clear();
    if (!removed.isEmpty())
        sendEntriesChanged(QStringList(), removed, QStringList());
}

void MockRomsManageBackend::setSystems(const QVariantList &records)
{
    static const QRegularExpression grammar(QStringLiteral("^[a-z0-9_]{1,32}$"));
    m_systems.clear();
    for (const QVariant &r : records) {
        const QVariantMap record = r.toMap();
        const QString id = record.value(QStringLiteral("id")).toString();
        const QString name = record.value(QStringLiteral("name")).toString();
        if (grammar.match(id).hasMatch() && !name.isEmpty())
            m_systems.append({id, name});
    }
}

void MockRomsManageBackend::setArt(const QString &id, const QString &kind)
{
    m_art.insert(id, kind);
}

QVariantMap MockRomsManageBackend::artState() const
{
    return {{QStringLiteral("calls"), m_artCalls}, {QStringLiteral("files"), m_openFiles->load()}};
}

void MockRomsManageBackend::put(const QVariantList &records)
{
    QStringList added;
    QStringList changed;
    for (const QVariant &r : records) {
        QVariantMap record = r.toMap();
        const QString id = record.value(QStringLiteral("id")).toString();
        if (!isEntryId(id))
            continue;
        if (QVariantMap *known = entry(id)) {
            for (auto it = record.cbegin(); it != record.cend(); ++it)
                known->insert(it.key(), it.value());
            changed.append(id);
            continue;
        }
        const QString title = record.value(QStringLiteral("title"), id).toString();
        const QString sha1 = id + QStringLiteral("00000000");   // its own bytes: no other entry is a copy of it
        QVariantMap fresh = romEntry(id, title, record.value(QStringLiteral("system")).toString(), QString(),
                                     {fileMember(title + QStringLiteral(".bin"), 1024, sha1)}, 1, sha1, sha1);
        for (auto it = record.cbegin(); it != record.cend(); ++it)
            fresh.insert(it.key(), it.value());
        m_entries.append(fresh);
        added.append(id);
    }
    if (added.isEmpty() && changed.isEmpty())
        return;
    sendEntriesChanged(added, QStringList(), changed);
}

void MockRomsManageBackend::remove(const QStringList &ids)
{
    QStringList removed;
    for (const QString &id : ids) {
        const auto it = std::find_if(m_entries.begin(), m_entries.end(),
                                     [&id](const QVariantMap &e) { return e.value(QStringLiteral("id")).toString() == id; });
        if (it == m_entries.end())
            continue;
        m_entries.erase(it);
        m_ownTitles.remove(id);
        removed.append(id);
    }
    if (removed.isEmpty())
        return;
    sendEntriesChanged(QStringList(), removed, QStringList());
}

bool MockRomsManageBackend::setRole(const QString &role)
{
    if (role != QLatin1String("admin") && role != QLatin1String("standard") && role != QLatin1String("guest"))
        return false;
    m_role = role;
    return true;
}

// The door's gate (manager.rs admits()), in its order; "" when the caller is let in.
QString MockRomsManageBackend::gate(const Member &member) const
{
    if (!admitted())
        return NotAllowed;
    if (isAdminOnly(QString::fromLatin1(member.name)) && m_role != QLatin1String("admin"))
        return NotAllowed;
    return QString();
}

void MockRomsManageBackend::call(int call, const Member &member, const QVariantList &args)
{
    const QString name = QString::fromLatin1(member.name);
    QVariantList values;
    QString status = beforeGate(name);
    if (status.isEmpty())
        status = gate(member);
    if (status.isEmpty())
        status = handle(name, args, values);
    // A request that opened: its response waits for this reply.
    static const QStringList requests{QStringLiteral("Delete"), QStringLiteral("StartImport"), QStringLiteral("Play"),
                                      QStringLiteral("ChooseDefaultApp"), QStringLiteral("Move"), QStringLiteral("AddLocation"),
                                      QStringLiteral("RemoveLocation")};
    const bool opened = status == Ok && requests.contains(name);
    const QString request = opened ? values.value(0).toString() : QString();
    if (status != Ok)
        values.clear();
    const Member *m = &member;
    answerLater(name, [this, call, m, status, values, opened, request] {
        reply(call, *m, status, values);
        if (opened) {
            m_replied.insert(request);
            flushResponses();
        }
    });
}

// One member after the gate: the arguments, then a scripted word in GameData1's place, then the
// collection. `values` receives the out-arguments after status.
QString MockRomsManageBackend::handle(const QString &name, const QVariantList &args, QVariantList &values)
{
    const QString scripted = this->scripted(name);
    if (name == QLatin1String("ListEntries")) {
        const QVariantMap filter = args.value(0).toMap();
        if (!isFilter(filter))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        QList<QVariantMap> page = taken(filter);
        std::sort(page.begin(), page.end(), collectionOrder);
        const qsizetype offset = qsizetype(args.value(1).toUInt());
        const qsizetype limit = qMin<qsizetype>(args.value(2).toUInt(), MaxPage);
        QVariantList out;
        for (qsizetype i = offset; i < page.size() && out.size() < limit; ++i)
            out.append(page.at(i));
        values = {QVariant(out)};
        return Ok;
    }
    if (name == QLatin1String("ListSystems")) {
        if (!scripted.isEmpty())
            return scripted;
        QVariantList out;
        for (const auto &s : m_systems) {
            uint entries = 0;
            qulonglong bytes = 0;
            for (const QVariantMap &e : m_entries) {
                if (e.value(QStringLiteral("system")).toString() != s.first)
                    continue;
                ++entries;
                for (const QVariant &m : e.value(QStringLiteral("members")).toList())
                    bytes += m.toMap().value(QStringLiteral("size")).toULongLong();
            }
            out.append(QVariantMap{{QStringLiteral("id"), s.first}, {QStringLiteral("name"), s.second},
                                   {QStringLiteral("entries"), entries}, {QStringLiteral("bytes"), bytes}});
        }
        values = {QVariant(out)};
        return Ok;
    }
    if (name == QLatin1String("Candidates")) {
        const QString query = args.value(1).toString();
        if (!isEntryId(args.value(0)) || (!query.isEmpty() && !isPlainText(args.value(1), MaxQuery)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        const QVariantMap *e = entry(args.value(0).toString());
        if (!e)
            return NotFound;
        values = {QVariant(candidatesFor(*e, query))};
        return Ok;
    }
    if (name == QLatin1String("FixMatch")) {
        const QVariantMap fix = args.value(1).toMap();
        if (!isEntryId(args.value(0)) || fix.size() != 1 || fix.first().metaType().id() != QMetaType::QString)
            return InvalidArgument;
        const QString key = fix.firstKey();
        const QString value = fix.first().toString();
        if ((key == QLatin1String("match") && (value.isEmpty() || !isPlainText(value, 64)))
            || (key == QLatin1String("title") && !isPlainText(value, MaxQuery))
            || (key != QLatin1String("match") && key != QLatin1String("title")))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        const QString id = args.value(0).toString();
        QVariantMap *e = entry(id);
        if (!e)
            return NotFound;
        if (key == QLatin1String("match")) {
            const QString system = e->value(QStringLiteral("system")).toString();
            const auto found = std::find_if(m_rows.cbegin(), m_rows.cend(), [&](const QVariantMap &r) {
                return r.value(QStringLiteral("match")).toString() == value && r.value(QStringLiteral("system")).toString() == system;
            });
            if (found == m_rows.cend())
                return NotFound;
            e->insert(QStringLiteral("match"), value);
            e->insert(QStringLiteral("identified"), true);
            e->insert(QStringLiteral("region"), found->value(QStringLiteral("region")));
            if (!m_ownTitles.contains(id))
                e->insert(QStringLiteral("title"), found->value(QStringLiteral("title")));
        } else {
            e->insert(QStringLiteral("title"), value);
            m_ownTitles.insert(id);
        }
        sendEntriesChanged(QStringList(), QStringList(), QStringList{id});
        return Ok;
    }
    if (name == QLatin1String("SetSystem")) {
        if (!isEntryIds(args.value(0)) || !isSystem(args.value(1)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        const QString system = args.value(1).toString();
        QVariantList kept;
        QStringList changed;
        const QStringList ids = args.value(0).toStringList();
        for (const QString &id : ids) {
            QVariantMap *e = entry(id);
            if (!e) {
                kept.append(QVariantMap{{QStringLiteral("id"), id}, {QStringLiteral("reason"), NotFound}});
                continue;
            }
            if (e->value(QStringLiteral("system")).toString() == system)
                continue;
            const QStringList members = memberSha1s(*e);
            const QVariantMap *twin = nullptr;
            for (const QVariantMap &other : std::as_const(m_entries)) {
                if (other.value(QStringLiteral("system")).toString() == system && memberSha1s(other) == members
                    && (!twin || other.value(QStringLiteral("id")).toString() < twin->value(QStringLiteral("id")).toString()))
                    twin = &other;
            }
            if (twin) {
                kept.append(QVariantMap{{QStringLiteral("id"), id}, {QStringLiteral("reason"), QStringLiteral("duplicate")},
                                        {QStringLiteral("twin"), twin->value(QStringLiteral("id"))},
                                        {QStringLiteral("twin_title"), twin->value(QStringLiteral("title"))}});
                continue;
            }
            if (m_kept.contains(id)) {
                kept.append(QVariantMap{{QStringLiteral("id"), id}, {QStringLiteral("reason"), QStringLiteral("failed")}});
                continue;
            }
            e->insert(QStringLiteral("system"), system);
            e->insert(QStringLiteral("match"), QString());
            e->insert(QStringLiteral("identified"), false);
            e->insert(QStringLiteral("art"), QString());
            changed.append(id);
        }
        values = {QVariant(kept)};
        if (!changed.isEmpty())
            sendEntriesChanged(QStringList(), QStringList(), changed);
        return Ok;
    }
    if (name == QLatin1String("Delete")) {
        if (!isEntryIds(args.value(0)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("delete"), args.value(0).toStringList(), {}}, values);
    }
    if (name == QLatin1String("Move")) {
        if (!isFilter(args.value(0).toMap()) || !isLocation(args.value(1)) || !args.value(2).toMap().isEmpty())
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("move"), {}, {}, args.value(0).toMap(), args.value(1).toString()}, values);
    }
    if (name == QLatin1String("AddLocation")) {
        if (!args.value(0).toMap().isEmpty())
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("add-location"), {}, {}}, values);
    }
    if (name == QLatin1String("RemoveLocation")) {
        if (!isEntryId(args.value(0)) || !args.value(1).toMap().isEmpty())
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("remove-location"), {}, {}, {}, args.value(0).toString()}, values);
    }
    if (name == QLatin1String("StartImport")) {
        const QVariantMap a = args.value(0).toMap();
        if (a.size() > 1 || (a.size() == 1 && (a.firstKey() != QLatin1String("location") || !isLocation(a.first()))))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("start-import"), {}, {}}, values);
    }
    if (name == QLatin1String("Play")) {
        if (!isEntryId(args.value(0)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("play"), {args.value(0).toString()}, {}}, values);
    }
    if (name == QLatin1String("HasApp")) {
        if (!isEntryId(args.value(0)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        const QString id = args.value(0).toString();
        const QVariantMap *e = entry(id);
        const QString system = e ? e->value(QStringLiteral("system")).toString() : QString();
        if (system.isEmpty())   // Library1 lists no entry that needs a system
            return NotFound;
        const bool port = !m_apps.value(QStringLiteral("rom:") + id).names.isEmpty();
        values = {port || !appsOf(system).names.isEmpty()};
        return Ok;
    }
    if (name == QLatin1String("DefaultApp")) {
        if (!isSystem(args.value(0)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        const Apps apps = appsOf(args.value(0).toString());
        const QString only = apps.names.size() == 1 ? apps.names.first() : QString();
        values = {apps.chosen.isEmpty() ? only : apps.chosen, !apps.chosen.isEmpty(), !apps.names.isEmpty()};
        return Ok;
    }
    if (name == QLatin1String("ChooseDefaultApp")) {
        if (!isSystem(args.value(0)))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        return openRequestFor({{}, QStringLiteral("choose-default-app"), {}, args.value(0).toString()}, values);
    }
    if (name == QLatin1String("ListLocations")) {
        if (!scripted.isEmpty())
            return scripted;
        QVariantList locations{locationRecord(Internal)};
        for (const Drive &drive : std::as_const(m_drives))
            locations.append(locationRecord(drive.id));
        values = {QVariant(locations)};
        return Ok;
    }
    if (name == QLatin1String("GetSettings")) {
        if (!scripted.isEmpty())
            return scripted;
        values = {m_settings};
        return Ok;
    }
    if (name == QLatin1String("SetSetting")) {
        const QVariant value = args.value(1);
        if (!isPlainText(args.value(0), MaxSetting) || args.value(0).toString() != QLatin1String("artwork")
            || value.metaType().id() != QMetaType::Bool)
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        m_settings.insert(QStringLiteral("artwork"), value.toBool());
        return Ok;
    }
    if (name == QLatin1String("ListJobs")) {
        if (!scripted.isEmpty())
            return scripted;
        QVariantList out;
        for (const QVariantMap &j : m_jobs)
            out.append(j);
        values = {QVariant(out)};
        return Ok;
    }
    if (name == QLatin1String("CancelJob")) {
        if (!isPlainText(args.value(0), MaxJobId) || args.value(0).toString().isEmpty())
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        QVariantMap *j = job(args.value(0).toString());
        if (!j)
            return NotFound;
        // GameData1's rule: an admin any job, any other profile only the jobs it started.
        if (!j->value(QStringLiteral("mine")).toBool() && m_role != QLatin1String("admin"))
            return NotAllowed;
        // GameData1's too: a job is stopped while the drive is read or copied from; once its games are added it ends as it would.
        if (j->value(QStringLiteral("state")).toString() != QLatin1String("finished")
            && j->value(QStringLiteral("phase")).toString() != QLatin1String("add")) {
            j->insert(QStringLiteral("state"), QStringLiteral("finished"));
            j->insert(QStringLiteral("status"), QStringLiteral("cancelled"));
            send("JobChanged", {*j});
        }
        return Ok;
    }
    if (name == QLatin1String("ImportAvailable")) {
        if (!scripted.isEmpty())
            return scripted;
        values = {m_importAvailable};
        return Ok;
    }
    if (name == QLatin1String("OpenArt")) {
        const QStringList ids = args.value(0).toStringList();
        m_artCalls.append(QVariant(ids));
        if (ids.isEmpty() || ids.size() > MaxArtIds || !std::all_of(ids.cbegin(), ids.cend(), [](const QString &id) { return isEntryId(id); }))
            return InvalidArgument;
        if (!scripted.isEmpty())
            return scripted;
        QVariantList out;
        QSet<QString> given;
        for (const QString &id : ids) {
            const QVariantMap *e = entry(id);
            const QString kind = m_art.value(id);
            QString token = e ? e->value(QStringLiteral("art")).toString() : QString();
            if (token.isEmpty() || kind == QLatin1String("left-out") || given.contains(id))
                continue;
            given.insert(id);
            if (kind == QLatin1String("newer"))
                token = kind;
            out.append(QVariantMap{{QStringLiteral("id"), id}, {QStringLiteral("token"), token},
                                   {QStringLiteral("file"), QVariant::fromValue(DoorFilePtr(std::make_shared<MockArtFile>(id + token, kind, m_openFiles)))}});
        }
        values = {QVariant(out)};
        return Ok;
    }
    if (name == QLatin1String("DeleteArtwork")) {
        if (!scripted.isEmpty())
            return scripted;
        // GameData1's DeleteArtwork: every token goes, entries that need a system included; the entries
        // that had one are announced in `changed`.
        QStringList changed;
        for (QVariantMap &e : m_entries) {
            if (e.value(QStringLiteral("art")).toString().isEmpty())
                continue;
            e.insert(QStringLiteral("art"), QString());
            changed.append(e.value(QStringLiteral("id")).toString());
        }
        if (!changed.isEmpty())
            sendEntriesChanged(QStringList(), QStringList(), changed);
        return Ok;
    }
    return QStringLiteral("failed");
}

// ListEntries' and Move's filter: known keys, each of its form.
bool MockRomsManageBackend::isFilter(const QVariantMap &filter) const
{
    static const QStringList states{QStringLiteral("unidentified"), QStringLiteral("needs-system"), QStringLiteral("unavailable")};
    for (auto it = filter.cbegin(); it != filter.cend(); ++it) {
        const QString &key = it.key();
        const QVariant &v = it.value();
        const bool ok = (key == QLatin1String("system") && isSystem(v)) || (key == QLatin1String("ids") && isEntryIds(v))
            || (key == QLatin1String("location") && isLocation(v))
            || (key == QLatin1String("state") && v.metaType().id() == QMetaType::QString && states.contains(v.toString()));
        if (!ok)
            return false;
    }
    return true;
}

// The entries it takes.
QList<QVariantMap> MockRomsManageBackend::taken(const QVariantMap &filter) const
{
    const QString state = filter.value(QStringLiteral("state")).toString();
    const QStringList ids = filter.value(QStringLiteral("ids")).toStringList();
    QList<QVariantMap> out;
    for (const QVariantMap &e : m_entries) {
        if (filter.contains(QStringLiteral("system")) && e.value(QStringLiteral("system")) != filter.value(QStringLiteral("system")))
            continue;
        if (filter.contains(QStringLiteral("ids")) && !ids.contains(e.value(QStringLiteral("id")).toString()))
            continue;
        if (filter.contains(QStringLiteral("location")) && e.value(QStringLiteral("location")) != filter.value(QStringLiteral("location")))
            continue;
        if (state == QLatin1String("unidentified") && e.value(QStringLiteral("identified")).toBool())
            continue;
        if (state == QLatin1String("needs-system") && !e.value(QStringLiteral("system")).toString().isEmpty())
            continue;
        if (state == QLatin1String("unavailable") && e.value(QStringLiteral("available")).toBool())
            continue;
        out.append(e);
    }
    return out;
}

QStringList MockRomsManageBackend::idsAt(const QString &location) const
{
    QStringList ids;
    for (const QVariantMap &e : taken({{QStringLiteral("location"), location}}))
        ids.append(e.value(QStringLiteral("id")).toString());
    return ids;
}

void MockRomsManageBackend::startJob(const QString &id, const QString &kind, const QString &title, const QString &location,
                                     const QString &phase)
{
    const QVariantMap j{{QStringLiteral("id"), id},
                        {QStringLiteral("kind"), kind},
                        {QStringLiteral("title"), title},
                        {QStringLiteral("location"), location},
                        {QStringLiteral("state"), QStringLiteral("running")},
                        {QStringLiteral("status"), QString()},
                        {QStringLiteral("reason"), QString()},
                        {QStringLiteral("phase"), phase},
                        {QStringLiteral("percent"), 0u},
                        {QStringLiteral("bytes_done"), qulonglong(0)},
                        {QStringLiteral("bytes_total"), qulonglong(41024)},
                        {QStringLiteral("rate_bps"), qulonglong(0)},
                        {QStringLiteral("eta_s"), 0u},
                        {QStringLiteral("started"), qlonglong(1764547200)},
                        {QStringLiteral("finished"), qlonglong(0)},
                        {QStringLiteral("added"), 0u},
                        {QStringLiteral("bytes_added"), qulonglong(0)},
                        {QStringLiteral("duplicates"), 0u},
                        {QStringLiteral("not_games"), 0u},
                        {QStringLiteral("problems"), 0u},
                        {QStringLiteral("moved"), 0u},
                        {QStringLiteral("bytes_moved"), qulonglong(0)},
                        {QStringLiteral("mine"), true}};
    m_jobs.append(j);
    send("JobChanged", {j});
}

bool MockRomsManageBackend::isSystem(const QVariant &v) const
{
    return v.metaType().id() == QMetaType::QString
        && std::any_of(m_systems.cbegin(), m_systems.cend(), [&v](const auto &s) { return s.first == v.toString(); });
}

MockRomsManageBackend::Apps MockRomsManageBackend::appsOf(const QString &system) const
{
    return m_apps.value(QStringLiteral("system:") + system, {{QStringLiteral("Mock Emulator")}, QString()});
}

bool MockRomsManageBackend::setApps(const QString &item, const QStringList &names, const QString &chosen)
{
    const QString id = item.section(QLatin1Char(':'), 1);
    const bool system = item.startsWith(QLatin1String("system:")) && isSystem(id);
    const bool game = item.startsWith(QLatin1String("rom:")) && entry(id);
    if (!(system || game) || !(chosen.isEmpty() || (system && names.contains(chosen))))
        return false;
    m_apps.insert(item, {names, chosen});
    return true;
}

QString MockRomsManageBackend::openRequestFor(const Request &request, QVariantList &values)
{
    if (!m_open.id.isEmpty())
        return Busy;   // one request per instance, across both ROM doors
    m_open = request;
    m_open.id = hexId(++m_nextId);
    values = {m_open.id};
    return Ok;
}

bool MockRomsManageBackend::answer(const QString &status)
{
    if (m_open.id.isEmpty() || !endsWith(m_open.action, status))
        return false;
    // As on a console: an "ok" for a location that is not there is not taken, and the request waits for its "not-found".
    if (status == Ok && (m_open.action == QLatin1String("move") || m_open.action == QLatin1String("remove-location"))
        && m_open.location != Internal && !drive(m_open.location))
        return false;
    const Request request = m_open;
    m_open = Request();
    QString jobId;
    if (status == Ok && request.action == QLatin1String("delete")) {
        QStringList removed;
        for (const QString &id : request.ids) {
            const auto it = std::find_if(m_entries.begin(), m_entries.end(),
                                         [&id](const QVariantMap &e) { return e.value(QStringLiteral("id")).toString() == id; });
            if (it != m_entries.end()) {
                m_entries.erase(it);
                removed.append(id);
            }
        }
        if (!removed.isEmpty())
            sendEntriesChanged(QStringList(), removed, QStringList());
    } else if (status == Ok && request.action == QLatin1String("choose-default-app")) {
        Apps apps = appsOf(request.system);
        for (const QString &name : std::as_const(apps.names)) {
            if (name != apps.chosen) {
                setApps(QStringLiteral("system:") + request.system, apps.names, name);
                break;
            }
        }
    } else if (status == Ok && request.action == QLatin1String("start-import")) {
        jobId = hexId(++m_nextId);
        startJob(jobId, QStringLiteral("rom-import"), QStringLiteral("USB drive"), Internal, QStringLiteral("scan"));
    } else if (status == Ok && request.action == QLatin1String("move")) {
        const QList<QVariantMap> asked = taken(request.filter);
        if (std::any_of(asked.cbegin(), asked.cend(), [&request](const QVariantMap &e) { return e.value(QStringLiteral("location")) != request.location; })) {
            jobId = hexId(++m_nextId);
            startJob(jobId, QStringLiteral("rom-move"), locationRecord(request.location).value(QStringLiteral("name")).toString(),
                     request.location, QStringLiteral("copy"));
            m_moves.insert(jobId, request);
        }
    } else if (status == Ok && request.action == QLatin1String("add-location")) {
        setDriveLocation({{QStringLiteral("state"), QStringLiteral("present")}});
    } else if (status == Ok && request.action == QLatin1String("remove-location")) {
        remove(idsAt(request.location));
        setDriveLocation({{QStringLiteral("id"), request.location}, {QStringLiteral("state"), QStringLiteral("none")}});
    }
    m_outbox.append({request.id, status, jobId});
    flushResponses();
    return true;
}

// ManageResponse goes to the instance's connections, registered or not, but never before the request's
// call replied its id (Platform1.xml; roms_manage.rs replied()).
void MockRomsManageBackend::flushResponses()
{
    for (qsizetype i = 0; i < m_outbox.size();) {
        const Response r = m_outbox.at(i);
        if (!m_replied.contains(r.request)) {
            ++i;
            continue;
        }
        m_outbox.removeAt(i);
        m_replied.remove(r.request);
        const Member *m = member(RomsManageInterface, "ManageResponse");
        QTimer::singleShot(0, this, [this, m, r] { notify(*m, {r.request, r.status, r.job}); });
    }
}

void MockRomsManageBackend::sendEntriesChanged(QStringList added, QStringList removed, QStringList changed)
{
    if (added.size() + removed.size() + changed.size() > MaxPage) {   // too many: all three empty, "list again"
        added.clear();
        removed.clear();
        changed.clear();
    }
    send("EntriesChanged", {added, removed, changed});
}

bool MockRomsManageBackend::fire(const QString &event, const QVariant &value)
{
    if (event == QLatin1String("entries-changed")) {
        const QVariantMap v = contractValue(value).toMap();
        QList<QStringList> lists;
        for (const char *key : {"added", "removed", "changed"}) {
            QStringList ids;
            for (const QString &id : v.value(QLatin1String(key)).toStringList()) {
                if (isEntryId(id))
                    ids.append(id);
            }
            lists.append(ids);
        }
        sendEntriesChanged(lists.at(0), lists.at(1), lists.at(2));
        return true;
    }
    if (event == QLatin1String("job-changed")) {
        const QVariantMap j = servedRecord(*record(QStringLiteral("ManageJob")), value.toMap());
        if (QVariantMap *known = job(j.value(QStringLiteral("id")).toString()))
            *known = j;
        else
            m_jobs.append(j);
        if (j.value(QStringLiteral("status")) == Ok)
            finishMove(j.value(QStringLiteral("id")).toString());
        send("JobChanged", {j});
        return true;
    }
    if (event == QLatin1String("locations-changed")) {
        send("LocationsChanged", {});
        return true;
    }
    if (event == QLatin1String("drive-location"))
        return setDriveLocation(value.toMap());
    if (event == QLatin1String("import-available")) {
        m_importAvailable = value.toBool();
        send("ImportAvailableChanged", {m_importAvailable});
        return true;
    }
    qWarning("ruya-platform-binding: mockFire: no RomsManage event \"%s\"", qPrintable(event));
    return false;
}

// {state, id, name, free, ids}: the location `id` on a drive (the mock's own without one) is `state`; what the value leaves
// out stays as it was. With `ids` it holds those entries, and one it held before is inside again.
bool MockRomsManageBackend::setDriveLocation(const QVariantMap &value)
{
    static const QStringList states = {QStringLiteral("none"), QStringLiteral("present"), QStringLiteral("read-only"), Absent};
    const QString state = value.value(QStringLiteral("state")).toString();
    const QString id = value.value(QStringLiteral("id"), DriveLocation).toString();
    if (!states.contains(state) || !isEntryId(id))
        return false;
    const bool gone = state == states.first();
    const bool named = value.contains(QStringLiteral("ids"));
    const QStringList ids = gone ? QStringList() : named ? value.value(QStringLiteral("ids")).toStringList() : idsAt(id);
    if (gone) {
        m_drives.removeIf([&id](const Drive &d) { return d.id == id; });
    } else {
        if (!drive(id))
            m_drives.append({id, QStringLiteral("Mock drive"), QString(), 64ull * 1024 * 1024 * 1024});
        Drive *known = drive(id);
        known->state = state;
        known->name = value.value(QStringLiteral("name"), known->name).toString();
        known->free = value.value(QStringLiteral("free"), known->free).toULongLong();
    }
    QStringList changed;
    for (QVariantMap &e : m_entries) {
        const bool here = ids.contains(e.value(QStringLiteral("id")).toString());
        if (!here && e.value(QStringLiteral("location")) != id)
            continue;   // of another place, as the test gave it (an incomplete set too)
        if (place(e, here ? id : Internal))
            changed.append(e.value(QStringLiteral("id")).toString());
    }
    if (!changed.isEmpty())
        sendEntriesChanged({}, {}, changed);
    send("LocationsChanged", {});
    return true;
}

// Puts the entry at `location`; whether that changed the entry: its place, or whether it can be opened (its drive came or went).
bool MockRomsManageBackend::place(QVariantMap &entry, const QString &location)
{
    const Drive *on = drive(location);
    const bool available = !on || on->state != Absent;
    const bool changed = entry.value(QStringLiteral("location")) != location || entry.value(QStringLiteral("available")) != available;
    entry.insert(QStringLiteral("location"), location);
    entry.insert(QStringLiteral("available"), available);
    return changed;
}

// The move `job` ended "ok": the games it was asked for are at their new place, but those of a drive that is away.
void MockRomsManageBackend::finishMove(const QString &job)
{
    if (!m_moves.contains(job))
        return;
    const Request move = m_moves.take(job);
    QStringList changed;
    for (const QVariantMap &e : taken(move.filter)) {
        const QString id = e.value(QStringLiteral("id")).toString();
        if (e.value(QStringLiteral("available")).toBool() && place(*entry(id), move.location))
            changed.append(id);
    }
    if (!changed.isEmpty())
        sendEntriesChanged({}, {}, changed);
}

MockRomsManageBackend::Drive *MockRomsManageBackend::drive(const QString &id)
{
    const auto it = std::find_if(m_drives.begin(), m_drives.end(), [&id](const Drive &d) { return d.id == id; });
    return it == m_drives.end() ? nullptr : &*it;
}

// The Location record of `id`: the entries that are there, counted; a drive that is away or read-only has no room.
QVariantMap MockRomsManageBackend::locationRecord(const QString &id)
{
    const Drive *on = drive(id);
    const bool present = !on || on->state != Absent;
    const bool readOnly = on && on->state == QLatin1String("read-only");
    qulonglong bytes = 0;
    uint games = 0;
    uint needsSystem = 0;
    for (const QVariantMap &e : m_entries) {
        if (e.value(QStringLiteral("location")) != id)
            continue;
        ++(e.value(QStringLiteral("system")).toString().isEmpty() ? needsSystem : games);
        for (const QVariant &m : e.value(QStringLiteral("members")).toList())
            bytes += m.toMap().value(QStringLiteral("size")).toULongLong();
    }
    return {{QStringLiteral("id"), id},
            {QStringLiteral("name"), on ? on->name : QString()},
            {QStringLiteral("kind"), on ? QStringLiteral("drive") : Internal},
            {QStringLiteral("present"), present},
            {QStringLiteral("read_only"), readOnly},
            {QStringLiteral("entries"), games},
            {QStringLiteral("needs_system"), needsSystem},
            {QStringLiteral("bytes"), bytes},
            {QStringLiteral("free"), !on ? 64ull * 1024 * 1024 * 1024 : present && !readOnly ? on->free : 0}};
}

QVariantMap *MockRomsManageBackend::entry(const QString &id)
{
    for (QVariantMap &e : m_entries) {
        if (e.value(QStringLiteral("id")).toString() == id)
            return &e;
    }
    return nullptr;
}

QVariantMap *MockRomsManageBackend::job(const QString &id)
{
    for (QVariantMap &j : m_jobs) {
        if (j.value(QStringLiteral("id")).toString() == id)
            return &j;
    }
    return nullptr;
}

// Candidates: the rows of the entry's system (none for an entry that needs one). A query keeps the rows
// whose title holds every word of it, case ignored; "" gives the best guesses: the row of the entry's
// own sha1 first, then rows that share a word with its title.
QVariantList MockRomsManageBackend::candidatesFor(const QVariantMap &e, const QString &query) const
{
    const QString system = e.value(QStringLiteral("system")).toString();
    const QString own = e.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString();
    const QStringList titleWords = e.value(QStringLiteral("title")).toString().toLower().split(QRegularExpression(QStringLiteral("\\W+")), Qt::SkipEmptyParts);
    const QStringList queryWords = query.toLower().split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
    QVariantList first;
    QVariantList rest;
    for (const QVariantMap &r : m_rows) {
        if (system.isEmpty() || r.value(QStringLiteral("system")).toString() != system)
            continue;
        const QString title = r.value(QStringLiteral("title")).toString().toLower();
        if (!query.isEmpty()) {
            if (std::all_of(queryWords.cbegin(), queryWords.cend(), [&title](const QString &w) { return title.contains(w); }))
                rest.append(r);
        } else if (r.value(QStringLiteral("match")).toString() == own) {
            first.append(r);
        } else if (std::any_of(titleWords.cbegin(), titleWords.cend(), [&title](const QString &w) { return title.contains(w); })) {
            rest.append(r);
        }
    }
    QVariantList out = first + rest;
    return out.mid(0, MaxCandidates);
}
