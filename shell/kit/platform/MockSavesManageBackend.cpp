#include "MockSavesManageBackend.h"

#include <QRegularExpression>

#include <algorithm>

using namespace ruya::platform1;

namespace {

constexpr int MaxPage = 500;   // a page, GamesChanged's ids
constexpr double Now = 1790000000;   // when the newest save was made (Unix seconds)
constexpr double Day = 86400;
constexpr double MiB = 1024 * 1024;

const QString Ok = QStringLiteral("ok");
const QString NotAllowed = QStringLiteral("not-allowed");
const QString InvalidArgument = QStringLiteral("invalid-argument");
const QString NotFound = QStringLiteral("not-found");

const QString RacerApp = QStringLiteral("org.example.Racer");
const QString EmulatorApp = QStringLiteral("org.example.Emulator");
const QString BlockApp = QStringLiteral("org.example.Block");
const QString GoneApp = QStringLiteral("org.example.Gone");

// What setState() switches (MockSavesManageBackend.h).
const QString Listing = QStringLiteral("listing");
const QString Unread = QStringLiteral("unread");
const QString LowDisk = QStringLiteral("low-disk");
const QString Interrupted = QStringLiteral("interrupted");
const QString VersionsUnknown = QStringLiteral("versions-unknown");
const QString SlotsNotListed = QStringLiteral("slots-not-listed");

QString appName(const QString &app)
{
    static const QHash<QString, QString> names{{RacerApp, QStringLiteral("Turbo Racer")},
                                               {EmulatorApp, QStringLiteral("Pocket Emulator")},
                                               {BlockApp, QStringLiteral("Block Town")}};
    return names.value(app);
}

bool runs(const QString &app)
{
    return app == EmulatorApp;
}

bool isId(const QVariant &v)
{
    static const QRegularExpression re(QStringLiteral("^[0-9a-f]{32}$"));
    return v.metaType().id() == QMetaType::QString && re.match(v.toString()).hasMatch();
}

bool isAppId(const QVariant &v)
{
    static const QRegularExpression re(QStringLiteral("^[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z_][A-Za-z0-9_-]*){2,}$"));
    return v.toString().size() <= 255 && re.match(v.toString()).hasMatch();
}

QString text(const QVariantMap &record, const char *key)
{
    return record.value(QLatin1String(key)).toString();
}

bool flag(const QVariantMap &record, const char *key)
{
    return record.value(QLatin1String(key)).toBool();
}

// `record` with `more` in it; an empty string is an absent key.
QVariantMap with(QVariantMap record, const QVariantMap &more)
{
    for (auto it = more.cbegin(); it != more.cend(); ++it) {
        if (it.value().metaType().id() == QMetaType::QString && it.value().toString().isEmpty())
            record.remove(it.key());
        else
            record.insert(it.key(), it.value());
    }
    return record;
}

QVariantMap slot(const char *kind, const char *name, const QString &title, const QString &progress, double daysAgo, double size, int hours)
{
    return with({{QStringLiteral("kind"), QString::fromLatin1(kind)},
                 {QStringLiteral("slot"), QString::fromLatin1(name)},
                 {QStringLiteral("damaged"), false},
                 {QStringLiteral("newer"), false},
                 {QStringLiteral("saved_at"), Now - daysAgo * Day},
                 {QStringLiteral("size"), size},
                 {QStringLiteral("play_seconds"), hours * 3600.0},
                 {QStringLiteral("auto"), false},
                 {QStringLiteral("picture"), false},
                 {QStringLiteral("previous"), false}},
                {{QStringLiteral("title"), title}, {QStringLiteral("progress"), progress}});
}

QVariantMap game(const char *id, const QString &app, const QString &title, double daysAgo, const QVariantList &slotList)
{
    double bytes = 0;
    for (const QVariant &s : slotList)
        bytes += s.toMap().value(QStringLiteral("size")).toDouble();
    return {{QStringLiteral("id"), QString::fromLatin1(id)},
            {QStringLiteral("app"), app},
            {QStringLiteral("title"), title},
            {QStringLiteral("block"), false},
            {QStringLiteral("bytes"), bytes},
            {QStringLiteral("changed"), Now - daysAgo * Day},
            {QStringLiteral("too_large"), false},
            {QStringLiteral("unreadable"), false},
            {QStringLiteral("states_left_out"), false},
            {QStringLiteral("slots"), slotList}};
}

QVariantMap version(const QString &id, const QString &gameId, const QString &app, const QString &reason, double time, double bytes,
                    const QVariantList &slotList)
{
    return with({{QStringLiteral("id"), id},
                 {QStringLiteral("game"), gameId},
                 {QStringLiteral("app"), app},
                 {QStringLiteral("damaged"), false},
                 {QStringLiteral("newer"), false},
                 {QStringLiteral("time"), time},
                 {QStringLiteral("kept"), false},
                 {QStringLiteral("all"), reason == QLatin1String("deleted")},
                 {QStringLiteral("bytes"), bytes},
                 {QStringLiteral("app_version"), QStringLiteral("1.4.2")},
                 {QStringLiteral("states_left_out"), false},
                 {QStringLiteral("slots_left_out"), 0},
                 {QStringLiteral("slots"), slotList},
                 {QStringLiteral("slots_not_listed"), false}},
                {{QStringLiteral("reason"), reason}});
}

// `v` as the console tells it when it knows nothing of what is in it (damaged, or a newer console's).
QVariantMap unknown(QVariantMap v, const char *why)
{
    for (const char *key : {"reason", "app_version"})
        v.remove(QLatin1String(key));
    v.insert(QStringLiteral("slots"), QVariantList());
    v.insert(QLatin1String(why), true);
    if (flag(v, "damaged"))
        v.remove(QStringLiteral("time"));
    return v;
}

} // namespace

MockSavesManageBackend::MockSavesManageBackend(MockDoorConnection *connection, QObject *parent)
    : MockManagerDoor(SavesManageInterface, connection, parent)
{
    reset();
}

void MockSavesManageBackend::reset()
{
    resetDoor();
    clear();
    const QString racer = QStringLiteral("5a000000000000000000000000000001");
    const QString block = QStringLiteral("5a000000000000000000000000000003");
    const QString deleted = QStringLiteral("5a000000000000000000000000000004");
    const QString gone = QStringLiteral("5a000000000000000000000000000005");
    const QString title = QStringLiteral("Turbo Racer");
    const QVariantMap first = slot("save", "slot1", title, QStringLiteral("Cup 3 of 8"), 0, 24000, 9);
    QVariantMap damaged{{QStringLiteral("kind"), QStringLiteral("save")},
                        {QStringLiteral("slot"), QStringLiteral("slot2")},
                        {QStringLiteral("damaged"), true},
                        {QStringLiteral("newer"), false},
                        {QStringLiteral("picture"), false}};
    const QVariantList racerSlots{first,
                                  with(slot("save", "autosave", title, QStringLiteral("Cup 3, race 2"), 0, 24000, 9),
                                       {{QStringLiteral("auto"), true}}),
                                  damaged, slot("state", "quick", title, QStringLiteral("Race 2, lap 1"), 1, 900000, 8)};
    const QVariantList older{slot("save", "slot1", title, QStringLiteral("Cup 2 of 8"), 9, 24000, 5)};
    const QString quest = QStringLiteral("Moon Quest");
    const QString friendly = QStringLiteral("Old Friend");
    m_games = {
        game("5a000000000000000000000000000001", RacerApp, title, 0, racerSlots),
        with(game("5a000000000000000000000000000002", EmulatorApp, quest, 2, {slot("save", "battery", quest, QString(), 2, 8192, 0)}),
             {{QStringLiteral("system"), QStringLiteral("snes")}}),
        with(game("5a000000000000000000000000000003", BlockApp, QStringLiteral("Block Town"), 4, {}),
             {{QStringLiteral("block"), true}, {QStringLiteral("bytes"), 700 * MiB}}),
        game("5a000000000000000000000000000004", RacerApp, QStringLiteral("Turbo Racer Demo"), 5, {}),
        game("5a000000000000000000000000000005", GoneApp, friendly, 90, {}),
    };
    const auto id = [](int n) { return QStringLiteral("5b00000000000000000000000000000%1").arg(n); };
    m_versions = {
        version(id(1), racer, RacerApp, QStringLiteral("played"), Now, 24000, {first}),
        unknown(version(id(6), QString(), BlockApp, QString(), Now - 4 * Day, 0, {}), "damaged"),
        version(id(7), block, BlockApp, QStringLiteral("crashed"), Now - 4 * Day, 690 * MiB, {}),
        version(id(4), deleted, RacerApp, QStringLiteral("deleted"), Now - 5 * Day, 24000, older),
        with(version(id(2), racer, RacerApp, QStringLiteral("kept"), Now - 9 * Day, 24000, older), {{QStringLiteral("kept"), true}}),
        unknown(version(id(3), racer, RacerApp, QString(), Now - 20 * Day, 24000, {}), "newer"),
        version(id(5), gone, GoneApp, QStringLiteral("played"), Now - 90 * Day, 24000,
                {slot("save", "main", friendly, QStringLiteral("The end"), 90, 24000, 40)}),
    };
}

void MockSavesManageBackend::clear()
{
    m_games.clear();
    m_versions.clear();
    m_jobs.clear();
    m_states.clear();
    m_made = 0;
}

bool MockSavesManageBackend::setState(const QString &state, bool on)
{
    if (!QStringList{Listing, Unread, LowDisk, Interrupted, VersionsUnknown, SlotsNotListed}.contains(state)) {
        qWarning("ruya-platform-binding: mockState: no SavesManage state \"%s\"", qPrintable(state));
        return false;
    }
    if (m_states.contains(state) != on) {
        if (on)
            m_states.insert(state);
        else
            m_states.remove(state);
        sendGamesChanged({});
    }
    return true;
}

bool MockSavesManageBackend::is(const QString &state, const QString &app) const
{
    return app == RacerApp && m_states.contains(state);
}

void MockSavesManageBackend::call(int call, const Member &member, const QVariantList &args)
{
    const QString name = QString::fromLatin1(member.name);
    QVariantList values;
    QString status = beforeGate(name);
    if (status.isEmpty())
        status = admitted() ? handle(name, args, values) : NotAllowed;
    if (status != Ok)
        values.clear();
    const Member *m = &member;
    answerLater(name, [this, call, m, status, values] { reply(call, *m, status, values); });
}

// One member after the gate: the arguments, then a scripted word in Saves1's place, then the saves. `values` receives the
// out-arguments after status.
QString MockSavesManageBackend::handle(const QString &name, const QVariantList &args, QVariantList &values)
{
    const bool paged = name.startsWith(QLatin1String("List")) && name != QLatin1String("ListJobs");
    const uint offset = paged ? args.value(args.size() - 2).toUInt() : 0;
    const uint limit = paged ? args.value(args.size() - 1).toUInt() : 0;
    const QString of = args.value(0).toString();
    const bool takesId = !QStringList{QStringLiteral("ListGames"), QStringLiteral("ListJobs"), QStringLiteral("ListDamaged")}.contains(name);
    if (limit > MaxPage || (takesId && !isId(args.value(0))) || (name == QLatin1String("ListDamaged") && !isAppId(args.value(0))))
        return InvalidArgument;
    if (const QString word = scripted(name); !word.isEmpty())
        return word;
    const auto page = [&](const QVariantList &all) {
        values = {uint(all.size()), all.mid(offset, limit)};
        return Ok;
    };
    const auto versionsOf = [this](const char *key, const QString &value, bool damaged) {
        QVariantList out;
        for (const QVariantMap &v : std::as_const(m_versions)) {
            if (text(v, key) != value || flag(v, "damaged") != damaged)
                continue;
            const bool untold = is(SlotsNotListed, text(v, "app")) && !v.value(QStringLiteral("slots")).toList().isEmpty();
            out.append(untold ? with(v, {{QStringLiteral("slots"), QVariantList()}, {QStringLiteral("slots_not_listed"), true}}) : v);
        }
        return out;
    };

    // Until the saves are read there is no game and no version.
    const bool known = !m_states.contains(Listing) && !m_states.contains(Unread);
    if (name == QLatin1String("ListGames")) {
        QVariantList games;
        for (const QVariantMap &g : std::as_const(m_games))
            games.append(gameRecord(g));
        page(known ? games : QVariantList());
        QVariantMap summary{{QStringLiteral("known"), known},
                            {QStringLiteral("listing"), m_states.contains(Listing)},
                            {QStringLiteral("bytes"), known ? versionBytes() : 0.0},
                            {QStringLiteral("low_disk"), m_states.contains(LowDisk)},
                            {QStringLiteral("left_out"), false}};
        if (known)
            summary.insert(QStringLiteral("limit"), 2048 * MiB);
        values.append(QVariant(known ? appRecords() : QVariantList()));
        values.append(summary);
        return Ok;
    }
    if (name == QLatin1String("ListJobs")) {
        QVariantList jobs;
        for (const QVariantMap &j : std::as_const(m_jobs))
            jobs.append(j);
        values = {QVariant(jobs)};
        return Ok;
    }
    if (!known)
        return NotFound;
    if (name == QLatin1String("ListDamaged")) {
        const bool known = std::any_of(m_games.cbegin(), m_games.cend(), [&](const QVariantMap &g) { return text(g, "app") == of; });
        return known ? page(versionsOf("app", of, true)) : NotFound;
    }
    if (name == QLatin1String("SetKept")) {
        QVariantMap *v = find(m_versions, of);
        if (!v)
            return NotFound;
        const QString app = text(*v, "app");
        if (is(Interrupted, app))
            return Interrupted;
        const QString why = is(VersionsUnknown, app) ? QStringLiteral("too-many")
            : flag(*v, "newer")                      ? QStringLiteral("unsupported")
            : flag(*v, "damaged")                    ? QStringLiteral("damaged")
                                                     : QString();
        if (why.isEmpty())
            v->insert(QStringLiteral("kept"), args.value(1).toBool());
        values = {ran(QStringLiteral("set-kept"), text(*v, "game"), app, of, why)};
        return Ok;
    }

    const QVariantMap *g = find(m_games, of);
    if (!g)
        return NotFound;
    if (name == QLatin1String("ListSlots"))
        return page(g->value(QStringLiteral("slots")).toList());
    if (name == QLatin1String("ListVersions"))
        return page(versionsOf("game", of, false));
    if (name != QLatin1String("Keep"))
        return QStringLiteral("failed");

    const QString app = text(*g, "app");
    if (runs(app))
        return QStringLiteral("running");
    if (is(Interrupted, app))
        return Interrupted;
    if (app == BlockApp || is(VersionsUnknown, app)) {
        const QString why = app == BlockApp ? QStringLiteral("no-space") : QStringLiteral("too-many");
        values = {ran(QStringLiteral("keep"), of, app, QString(), why)};
        return Ok;
    }
    const double bytes = g->value(QStringLiteral("bytes")).toDouble();
    const auto newest = std::find_if(m_versions.begin(), m_versions.end(), [&](const QVariantMap &v) { return text(v, "game") == of; });
    QString kept;
    if (newest != m_versions.end() && (bytes == 0 || text(*newest, "reason") == QLatin1String("kept"))) {
        newest->insert(QStringLiteral("kept"), true);   // nothing changed since: that one is kept
        kept = text(*newest, "id");
    } else {
        QVariantList whole;
        for (const QVariant &s : g->value(QStringLiteral("slots")).toList()) {
            if (!flag(s.toMap(), "damaged"))
                whole.append(s);
        }
        kept = QStringLiteral("5c%1").arg(m_made + 1, 30, 16, QLatin1Char('0'));
        m_versions.prepend(with(version(kept, of, app, QStringLiteral("kept"), Now + m_made + 1, bytes, whole), {{QStringLiteral("kept"), true}}));
    }
    values = {ran(QStringLiteral("keep"), of, app, kept, QString())};
    return Ok;
}

QString MockSavesManageBackend::ran(const QString &kind, const QString &game, const QString &app, const QString &version, const QString &why)
{
    ++m_made;
    const QVariantMap *g = find(m_games, game);
    const QString id = QStringLiteral("job-%1").arg(m_made);
    // A copy's version has its id once it is made.
    const QVariantMap waiting = with({{QStringLiteral("id"), id},
                                      {QStringLiteral("kind"), kind},
                                      {QStringLiteral("app"), app},
                                      {QStringLiteral("state"), QStringLiteral("queued")},
                                      {QStringLiteral("status"), QString()},
                                      {QStringLiteral("reason"), QString()},
                                      {QStringLiteral("percent"), 0u},
                                      {QStringLiteral("position"), 1u},
                                      {QStringLiteral("started"), 0.0},
                                      {QStringLiteral("finished"), 0.0}},
                                     {{QStringLiteral("title"), g ? text(*g, "title") : QString()},
                                      {QStringLiteral("game"), game},
                                      {QStringLiteral("version"), kind == QLatin1String("keep") ? QString() : version}});
    putJob(waiting);
    QVariantMap ended = with(waiting, {{QStringLiteral("version"), version}});
    ended.insert(QStringLiteral("state"), QStringLiteral("finished"));
    ended.insert(QStringLiteral("status"), why.isEmpty() ? Ok : QStringLiteral("failed"));
    ended.insert(QStringLiteral("reason"), why);
    ended.insert(QStringLiteral("percent"), why.isEmpty() ? 100u : 0u);
    ended.insert(QStringLiteral("position"), 0u);
    ended.insert(QStringLiteral("started"), Now + m_made);
    ended.insert(QStringLiteral("finished"), Now + m_made);
    putJob(ended);
    if (why.isEmpty())
        sendGamesChanged({game});
    return id;
}

void MockSavesManageBackend::putJob(const QVariantMap &job)
{
    if (QVariantMap *known = find(m_jobs, text(job, "id")))
        *known = job;
    else
        m_jobs.append(job);
    send("JobChanged", {job});
}

void MockSavesManageBackend::sendGamesChanged(QStringList games)
{
    if (games.size() > MaxPage)   // too many: none, "read everything again"
        games.clear();
    send("GamesChanged", {games});
}

bool MockSavesManageBackend::fire(const QString &event, const QVariant &value)
{
    if (event == QLatin1String("games-changed")) {
        sendGamesChanged(contractValue(value).toStringList());
        return true;
    }
    if (event == QLatin1String("job-changed")) {
        putJob(servedRecord(*record(QStringLiteral("SavesJob")), value.toMap()));
        return true;
    }
    qWarning("ruya-platform-binding: mockFire: no SavesManage event \"%s\"", qPrintable(event));
    return false;
}

QVariantMap *MockSavesManageBackend::find(QList<QVariantMap> &records, const QString &id)
{
    const auto it = std::find_if(records.begin(), records.end(), [&](const QVariantMap &r) { return text(r, "id") == id; });
    return it == records.end() ? nullptr : &*it;
}

double MockSavesManageBackend::versionBytes() const
{
    double bytes = 0;
    for (const QVariantMap &v : m_versions)
        bytes += v.value(QStringLiteral("bytes")).toDouble();
    return bytes;
}

// A game with what is counted of it now.
QVariantMap MockSavesManageBackend::gameRecord(const QVariantMap &game) const
{
    QVariantMap out = game;
    out.remove(QStringLiteral("slots"));
    uint saves = 0;
    uint states = 0;
    for (const QVariant &s : game.value(QStringLiteral("slots")).toList())
        ++(text(s.toMap(), "kind") == QLatin1String("save") ? saves : states);
    uint count = 0;
    double bytes = 0;
    bool deleted = false;
    for (const QVariantMap &v : m_versions) {
        if (text(v, "game") != text(game, "id"))
            continue;
        if (count++ == 0 && text(v, "reason") == QLatin1String("deleted")) {
            deleted = true;
            out.insert(QStringLiteral("deleted_until"), v.value(QStringLiteral("time")).toDouble() + 30 * Day);
        }
        bytes += v.value(QStringLiteral("bytes")).toDouble();
    }
    const QString app = text(game, "app");
    return with(out, {{QStringLiteral("saves"), saves},
                      {QStringLiteral("states"), states},
                      {QStringLiteral("versions"), count},
                      {QStringLiteral("versions_bytes"), bytes},
                      {QStringLiteral("deleted"), deleted},
                      {QStringLiteral("running"), runs(app)},
                      {QStringLiteral("installed"), app != GoneApp}});
}

QVariantList MockSavesManageBackend::appRecords() const
{
    QStringList apps;
    for (const QVariantMap &g : m_games)
        apps.append(text(g, "app"));
    apps.sort();
    apps.removeDuplicates();
    QVariantList out;
    for (const QString &app : std::as_const(apps)) {
        double bytes = 0;
        double stays = 0;
        uint damaged = 0;
        for (const QVariantMap &v : m_versions) {
            if (text(v, "app") != app)
                continue;
            const double size = v.value(QStringLiteral("bytes")).toDouble();
            bytes += size;
            if (flag(v, "kept") || flag(v, "newer"))
                stays += size;
            damaged += flag(v, "damaged") ? 1 : 0;
        }
        out.append(with({{QStringLiteral("app"), app},
                         {QStringLiteral("bytes"), bytes},
                         {QStringLiteral("stays"), stays},
                         {QStringLiteral("full"), app == BlockApp},
                         {QStringLiteral("damaged"), damaged},
                         {QStringLiteral("interrupted"), is(Interrupted, app)},
                         {QStringLiteral("left_out"), false},
                         {QStringLiteral("versions_unknown"), is(VersionsUnknown, app)},
                         {QStringLiteral("running"), runs(app)},
                         {QStringLiteral("installed"), app != GoneApp}},
                        {{QStringLiteral("app_name"), appName(app)}}));
    }
    return out;
}
