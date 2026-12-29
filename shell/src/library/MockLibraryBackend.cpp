#include "MockLibraryBackend.h"
#include "MockArt.h"
#include "ProfileId.h"

#include <algorithm>
#include <utility>

#include <QDateTime>
#include <QHash>
#include <QRegularExpression>
#include <QSet>
#include <QTimer>

namespace {
// Steam items are per profile (ADR-045). The mock's three profiles (Player One, Ada, Sam) have the default
// Steam games, which the shell's tests sign in for, and so does nobody (""), for the tests that build a page
// without a signed-in Shell; a profile made later (p4 on) has none. (The service lists none for nobody.)
bool hasSteamGames(const QString &profile)
{
    static const QStringList profiles = {QString(), QStringLiteral("p1"), QStringLiteral("p2"), QStringLiteral("p3")};
    return profiles.contains(profile);
}

// The location a ROM that is not available is on: a drive that is away.
const QString MockDrive = QStringLiteral("d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0");

// lastPlayed: in the scenario; reset() moves it to the play record, but for a Steam game.
LibraryItem item(const char *id, const char *kind, const char *title, qlonglong lastPlayed)
{
    LibraryItem i;
    i.id = QString::fromLatin1(id);
    i.kind = QString::fromLatin1(kind);
    i.title = QString::fromLatin1(title);
    i.source = i.id.startsWith(QLatin1String("steam:")) ? QStringLiteral("steam") : QStringLiteral("flatpak");
    const QString key = i.id.mid(i.id.indexOf(QLatin1Char(':')) + 1);
    i.launch = i.source == QLatin1String("steam") ? QStringLiteral("steam://rungameid/") + key
                                                  : QStringLiteral("flatpak:") + key;
    i.lastPlayed = lastPlayed;
    return i;
}

// The contract's order: last played descending, then title (case-insensitive), then id.
bool before(const LibraryItem &a, const LibraryItem &b)
{
    if (a.lastPlayed != b.lastPlayed)
        return a.lastPlayed > b.lastPlayed;
    const int t = a.title.compare(b.title, Qt::CaseInsensitive);
    return t != 0 ? t < 0 : a.id < b.id;
}

// Library1's fixed order of a game's installations: a .play app, a Flatpak app, a Steam game, a ROM, then id.
int rank(const LibraryItem &i)
{
    return i.source == QLatin1String("rom") ? 3 : i.source == QLatin1String("steam") ? 2 : i.play ? 0 : 1;
}

// A ROM entry of the console's collection as Library1 serves it (RUY-144): one item per entry, a set
// included; no launch spec and no art (the "romart:<dir>" and "romsnaps:<dir>" scenarios give some).
LibraryItem rom(const char *entry, const char *title, const char *system, const char *systemName,
                int members, int discs)
{
    LibraryItem i;
    i.id = QStringLiteral("rom:") + QLatin1String(entry);
    i.kind = QStringLiteral("game");
    i.title = QString::fromUtf8(title);
    i.source = QStringLiteral("rom");
    i.romSystem = QLatin1String(system);
    i.romSystemName = QString::fromUtf8(systemName);
    i.romMembers = members;
    i.romDiscs = discs;
    return i;
}

// A title as the suggestions compare it: its letters and digits, lower case.
QString titleKey(const QString &title)
{
    QString out;
    for (const QChar c : title) {
        if (c.isLetterOrNumber())
            out.append(c.toLower());
    }
    return out;
}

// The game that holds installation id, or nullptr.
const LibraryItem *gameHolding(const QList<LibraryItem> &games, const QString &id)
{
    for (const LibraryItem &g : games) {
        for (const LibraryInstallation &i : g.installations) {
            if (i.id == id)
                return &g;
        }
    }
    return nullptr;
}
// The pointer points into `games`: a temporary list (gamesOf(...) passed straight in) dies at the end of
// the statement and leaves it dangling (RUY-137, a SIGSEGV on Fedora's Qt), so the compiler refuses one.
const LibraryItem *gameHolding(QList<LibraryItem> &&games, const QString &id) = delete;

// A resolution that found a runner.
LibraryResolution resolved(const char *runner, const char *source, const char *tested)
{
    LibraryResolution r;
    r.runner = QString::fromLatin1(runner);
    r.runnerSource = QString::fromLatin1(source);
    r.runnerTested = QString::fromLatin1(tested);
    return r;
}
} // namespace

namespace {
QList<MockLibraryBackend *> &liveBackends()
{
    static QList<MockLibraryBackend *> list;
    return list;
}

// SetPlayWith's system key, "system:<id>", which PlayWith and PlayWithCandidates also take as their item (ADR-048 A17.2).
const QRegularExpression &systemKeyPattern()
{
    static const QRegularExpression pattern(QRegularExpression::anchoredPattern(QStringLiteral("system:([a-z0-9_]{1,32})")));
    return pattern;
}
} // namespace

MockLibraryBackend::~MockLibraryBackend()
{
    liveBackends().removeAll(this);
}

void MockLibraryBackend::flatpakUninstalled(const QString &appId)
{
    for (MockLibraryBackend *b : std::as_const(liveBackends()))
        b->removeItem(QStringLiteral("flatpak:") + appId);
}

// The runners image/play/runners/ pins (ProtonGE11, Wine11: their runner.json), as Library1
// ListRunners lists them (folder name order).
QList<LibraryRunner> pinnedRunners()
{
    LibraryRunner proton;
    proton.family = QStringLiteral("proton-ge");
    proton.kind = QStringLiteral("proton");
    proton.version = QStringLiteral("GE-Proton11-13");
    proton.licence = QStringLiteral("BSD-3-Clause AND LGPL-2.1-or-later AND LGPL-2.0-or-later AND Zlib AND MIT AND OFL-1.1");
    proton.sourceUrl = QStringLiteral("https://github.com/GloriousEggroll/proton-ge-custom/releases/tag/GE-Proton11-13");
    LibraryRunner wine;
    wine.family = QStringLiteral("wine");
    wine.kind = QStringLiteral("wine");
    wine.version = QStringLiteral("wine-11.0");
    wine.licence = QStringLiteral("LGPL-2.1-or-later AND LGPL-2.1-only AND BSD-3-Clause AND BSD-2-Clause AND NCSA AND MIT "
                                  "AND Zlib AND IJG AND libpng-2.0 AND libtiff AND OLDAP-2.8 AND TU-Berlin-1.0 AND WTFPL");
    wine.sourceUrl = QStringLiteral("https://dl.winehq.org/wine/source/11.0/wine-11.0.tar.xz");
    return {proton, wine};
}

MockLibraryBackend::MockLibraryBackend(QObject *parent)
    : LibraryBackend(parent)
{
    liveBackends().append(this);
    reset(QString());
}

void MockLibraryBackend::listRunners()
{
    listRunnersDelayed(0);
}

void MockLibraryBackend::listImageApps()
{
    const quint64 request = beginImageAppsRequest();
    QTimer::singleShot(0, this, [this, request] {
        static const QString flatpak = QStringLiteral("flatpak:");
        QStringList all = m_imageApps;
        for (const LibraryItem &i : std::as_const(m_items)) {
            if (i.id.startsWith(flatpak))
                all.append(i.id.mid(flatpak.size()));
        }
        deliverInstalledApps(request, all, m_imageApps);
    });
}

void MockLibraryBackend::setImageApps(const QStringList &appIds)
{
    m_imageApps = appIds;
    listImageApps();
}

void MockLibraryBackend::listRunnersDelayed(int ms)
{
    const quint64 request = beginRunnersRequest();
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, snapshot = m_runners] {
        --m_pending;
        deliverRunners(request, snapshot);
    });
}

QString MockLibraryBackend::choiceStatus(const QString &profile, const QString &id) const
{
    if (!validProfileId(profile))
        return QStringLiteral("invalid");
    for (const LibraryItem &i : m_items) {
        if (i.id == id)
            return i.play ? QStringLiteral("ok") : QStringLiteral("not_play");
    }
    return QStringLiteral("unknown");
}

namespace {
bool knownChoice(const QString &choice)
{
    return choice == QLatin1String("package") || choice == QLatin1String("bundled") || choice == QLatin1String("system");
}
} // namespace

void MockLibraryBackend::getRunnerChoice(const QString &profile, const QString &id)
{
    const QString status = m_failing.contains(QLatin1String("get")) ? QStringLiteral("failed") : choiceStatus(profile, id);
    const QString choice = status == QLatin1String("ok") ? m_choices.value(profile).value(id, QStringLiteral("package")) : QString();
    QTimer::singleShot(0, this, [this, profile, id, status, choice] { emit runnerChoiceAnswered(profile, id, status, choice); });
}

void MockLibraryBackend::setRunnerChoice(const QString &profile, const QString &id, const QString &choice)
{
    const QString status = m_failing.contains(QLatin1String("set")) ? QStringLiteral("failed")
                           : knownChoice(choice)                    ? choiceStatus(profile, id)
                                                                    : QStringLiteral("invalid");
    bool changed = false;
    if (status == QLatin1String("ok")) {
        const QString before = m_choices.value(profile).value(id, QStringLiteral("package"));
        changed = before != choice;
        if (choice == QLatin1String("package")) {
            m_choices[profile].remove(id);
            if (m_choices.value(profile).isEmpty())
                m_choices.remove(profile);
        } else {
            m_choices[profile].insert(id, choice);
        }
    }
    QTimer::singleShot(0, this, [this, profile, id, choice, status, changed] {
        if (changed)
            emit runnerChoiceChanged(profile, id, choice);
        emit runnerChoiceSet(profile, id, choice, status);
    });
}

// A .play with a runner, or one that is refused (the mock has no launcher of Windows games).
static bool isWindows(const LibraryItem &item)
{
    return item.play && !(item.resolution.runner.isEmpty() && item.resolution.resolveError.isEmpty());
}

QString MockLibraryBackend::controllerPadsOfKind(const LibraryItem &item) const
{
    static const QString flatpak = QStringLiteral("flatpak:");
    const QString app = item.id.mid(flatpak.size());
    if (!item.id.startsWith(flatpak) || app.startsWith(QLatin1String("org.ruyaos.")))
        return QString();
    if (isWindows(item) || (!item.play && !m_emulates.value(app).isEmpty()))
        return QStringLiteral("xbox");
    return item.play || item.kind == QLatin1String("game") ? QStringLiteral("match") : QString();
}

QString MockLibraryBackend::controllerStatus(const QString &profile, const QString &id) const
{
    if (!validProfileId(profile))
        return QStringLiteral("invalid");
    for (const LibraryItem &i : m_items) {
        if (i.id == id)
            return controllerPadsOfKind(i).isEmpty() ? QStringLiteral("no_choice") : QStringLiteral("ok");
    }
    return QStringLiteral("unknown");
}

void MockLibraryBackend::getControllerChoice(int ask, const QString &profile, const QString &id)
{
    const QString status = m_failing.contains(QLatin1String("getcontroller")) ? QStringLiteral("failed")
                                                                             : controllerStatus(profile, id);
    QString choice, pads, why;
    if (status == QLatin1String("ok")) {
        const QString player = m_controllers.value(profile).value(id);
        const QString package = m_controllerPads.value(id);
        choice = player.isEmpty() ? QStringLiteral("auto") : player;
        if (!player.isEmpty()) {
            pads = player;
            why = QStringLiteral("player");
        } else if (!package.isEmpty()) {
            pads = package;
            why = QStringLiteral("package");
        } else {
            for (const LibraryItem &i : std::as_const(m_items)) {
                if (i.id == id)
                    pads = controllerPadsOfKind(i);
            }
            why = QStringLiteral("kind");
        }
    }
    if (m_controllerDelayMs < 0)
        return;                                 // a service that never answers
    QTimer::singleShot(m_controllerDelayMs, this, [this, ask, profile, id, status, choice, pads, why] {
        emit controllerChoiceAnswered(profile, id, status, choice, pads, why, ask);
    });
}

void MockLibraryBackend::setControllerChoice(const QString &profile, const QString &id, const QString &choice)
{
    static const QStringList known{QStringLiteral("auto"), QStringLiteral("match"), QStringLiteral("xbox")};
    const QString status = m_failing.contains(QLatin1String("setcontroller")) ? QStringLiteral("failed")
                           : known.contains(choice)                           ? controllerStatus(profile, id)
                                                                              : QStringLiteral("invalid");
    bool changed = false;
    if (status == QLatin1String("ok")) {
        QMap<QString, QString> &mine = m_controllers[profile];
        changed = mine.value(id, QStringLiteral("auto")) != choice;
        if (choice == QLatin1String("auto"))
            mine.remove(id);
        else
            mine.insert(id, choice);
    }
    QTimer::singleShot(0, this, [this, profile, id, choice, status, changed] {
        if (changed)
            emit controllerChoiceChanged(profile, id, choice);
        emit controllerChoiceSet(profile, id, choice, status);
    });
}

void MockLibraryBackend::resolveRunner(const QString &id, const QString &choice)
{
    // Profile-free: a valid stand-in profile id, so only the id and the choice decide.
    const QString status = m_failing.contains(QLatin1String("resolve")) ? QStringLiteral("failed")
                           : knownChoice(choice) ? choiceStatus(QStringLiteral("mock"), id)
                                                 : QStringLiteral("invalid");
    LibraryResolution resolution;
    if (status == QLatin1String("ok")) {
        const auto table = m_resolutions.constFind(id);
        if (table != m_resolutions.constEnd() && table->contains(choice)) {
            resolution = table->value(choice);
        } else {
            for (const LibraryItem &i : std::as_const(m_items)) {
                if (i.id == id)
                    resolution = i.resolution;
            }
        }
    }
    QTimer::singleShot(0, this, [this, id, choice, status, resolution] { emit runnerResolved(id, choice, status, resolution); });
}

void MockLibraryBackend::setResolution(const QString &id, const QString &choice, const LibraryResolution &resolution)
{
    m_resolutions[id].insert(choice, resolution);
    if (choice != QLatin1String("package"))
        return;
    for (LibraryItem &i : m_items) {
        if (i.id == id)
            i.resolution = resolution;
    }
    emit itemsChanged();
}

void MockLibraryBackend::reset(const QString &scenario)
{
    m_items.clear();
    m_playRecord.clear();
    // Every scenario has the image's pinned runner and no stored runner choice (RUY-959), and every
    // runner call answers (RUY-905).
    m_runners = pinnedRunners();
    m_choices.clear();
    m_controllers.clear();
    m_controllerPads.clear();
    m_resolutions.clear();
    m_failing.clear();
    m_controllerDelayMs = 0;
    m_failingInstallation.clear();
    m_playWithSetDelayMs = 0;
    m_playWithDelayMs = 0;
    m_holdHome = false;
    m_holdList = false;
    m_failList = false;
    m_heldReads.clear();
    // "samekey": two Flatpak apps that name the same key, one game for every profile.
    m_sameKey.clear();
    if (scenario == QLatin1String("samekey"))
        m_sameKey = {QStringLiteral("flatpak:org.example.Racer"), QStringLiteral("flatpak:org.example.Player")};
    m_failedReads.clear();
    m_links.clear();
    m_preferred.clear();
    m_versions.clear();
    m_unavailable.clear();
    m_places.clear();
    m_romSha1.clear();
    m_collectionRead = true;
    m_emulates.clear();
    m_playWith.clear();
    m_playWithAll.clear();
    m_temporaryGuests.clear();
    m_homes.clear();
    m_failingHome.clear();
    m_views.clear();
    m_failingViews.clear();
    m_holdViews = false;
    m_viewSetDelayMs = 0;
    m_viewSetCalls = 0;
    listRunners();
    setImageApps(scenario == QLatin1String("firstparty") ? QStringList{QStringLiteral("org.ruyaos.RomManager")} : QStringList());
    // "art:<dir>": the default library, each item with a picture from <dir> (tests only, T-281).
    const bool withArt = scenario.startsWith(QLatin1String("art:"));
    if (scenario != QLatin1String("empty")) {
        m_items = {
            // The newest is a Flatpak game: the Home hero offers Play only for items Session1 can
            // start (T-147), and most tests begin with Play focused.
            item("flatpak:org.example.Racer", "game", "Turbo Racer", 1761800000),
            item("steam:730", "game", "Counter Strike", 1761000000),
            item("steam:620", "game", "Portal 2", 1760500000),
            item("steam:440", "game", "Team Fortress", 1759000000),
            item("flatpak:org.example.Puzzle", "game", "Block Puzzle", 1758000000),
            item("steam:105600", "game", "Terraria", 1757000000),
            item("flatpak:org.example.Platformer", "game", "Pixel Hopper", 1755000000),
            item("steam:367520", "game", "Hollow Knight", 1750000000),
            item("flatpak:org.example.Player", "app", "Open Player", 1760000000),
            item("flatpak:org.example.Browser", "app", "Web Browser", 0),
        };
        // When each arrived (RUY-1880): three within the last 14 days, five older, the apps unknown (0), as the
        // service serves an image's own items.
        {
            const qlonglong now = QDateTime::currentSecsSinceEpoch();
            const qlonglong day = 24 * 60 * 60;
            const qlonglong ages[] = {2, 5, 60, 90, 12, 120, 200, 365, 0, 0};
            for (int n = 0; n < m_items.size(); ++n)
                m_items[n].added = ages[n] > 0 ? now - ages[n] * day : 0;
        }
        // "unlisted": one more Flatpak app that the Store's catalogue does not know (RUY-16: no Details row).
        if (scenario == QLatin1String("unlisted"))
            m_items.append(item("flatpak:org.example.Unlisted", "app", "Unlisted App", 1762000000));
        // "firstparty": the image's own app as Library1 lists it from the installation `ruyaos` (RUY-1855): kind app,
        // titled "ROM Manager" (the Name= of its desktop entry), never played, with an icon and no other art, as Library1
        // gives a Flatpak (RUY-458).
        if (scenario == QLatin1String("firstparty")) {
            LibraryItem manager = item("flatpak:org.ruyaos.RomManager", "app", "ROM Manager", 0);
            manager.art = {{QStringLiteral("icon"), QStringLiteral("qrc:/qt/qml/RuyaShell/assets/wallpapers/ember.jpg")}};
            m_items.append(manager);
        }
        // "apps": nine more apps, eleven with the default two: two rows of six covers at 1080p (RUY-1150, RUY-2083). Some
        // carry a wide picture (a tile) or only an icon, the rest neither; four have been used.
        // "apps:<dir>": those with icons from <dir>, one with a cover and one with neither (the shots).
        if (scenario == QLatin1String("apps") || scenario.startsWith(QLatin1String("apps:"))) {
            const QString bundled = QStringLiteral("qrc:/qt/qml/RuyaShell/assets/wallpapers/");
            auto picture = [&](const char *role, const char *file) {
                return QMap<QString, QString>{{QLatin1String(role), bundled + QLatin1String(file)}};
            };
            LibraryItem hub = item("flatpak:org.example.MediaHub", "app", "Media Hub", 1761900000);
            hub.art = picture("tile", "aurora.jpg");
            LibraryItem files = item("flatpak:org.example.Files", "app", "Files", 1761500000);
            files.art = picture("icon", "ember.jpg");
            LibraryItem weather = item("flatpak:org.example.Weather", "app", "Weather", 1761000000);
            weather.art = picture("icon", "lagoon.jpg");
            LibraryItem music = item("flatpak:org.example.Music", "app", "Music Player", 1760500000);
            music.art = picture("tile", "dusk.jpg");
            m_items.append({hub, files, weather, music,
                            item("flatpak:org.example.Calculator", "app", "Calculator", 0),
                            item("flatpak:org.example.Notes", "app", "Notes", 0),
                            item("flatpak:org.example.Terminal", "app", "Terminal", 0),
                            item("flatpak:org.example.Clock", "app", "Clock", 0),
                            item("flatpak:org.example.Photos", "app", "Photo Viewer", 0)});
            if (scenario.startsWith(QLatin1String("apps:"))) {
                const QString dir = scenario.mid(5) + QLatin1Char('/');
                for (int i = 0; i < m_items.size() - 1; ++i) {
                    if (m_items[i].kind == QLatin1String("app"))
                        m_items[i].art.insert(QStringLiteral("icon"), dir + QStringLiteral("appicon%1.png").arg(i % 3));
                }
                m_items[m_items.size() - 2].art.insert(QStringLiteral("cover"), dir + QStringLiteral("playcover.png"));
            }
        }
        // "manygames": eight more games, sixteen with the default eight: rows of 6, 6 and 4 covers at 1080p (the Games
        // grid that scrolls by rows, RUY-1336).
        // "covers:<dir>": the same games with one art role each from <dir>, the shapes a cover card gets (04 §5.9, RUY-1954):
        // a 2:3 cover, a 1.43 box, a 0.55 box, a .play cover, a wide card, a tile and none; the last has a square one; one title takes two lines.
        // "home:<dir>": those, the last four never played and new (1, 2, 4 and 13 days): Home with a Recently added row (RUY-1881).
        const bool home = scenario.startsWith(QLatin1String("home:"));
        const bool covers = home || scenario.startsWith(QLatin1String("covers:"));
        // "versions": the same sixteen games and four ROM games never played (RUY-2182): two versions of one long name, a name whose
        // region only its record has, and one whose drive is absent.
        const bool versions = scenario == QLatin1String("versions");
        if (scenario == QLatin1String("manygames") || covers || versions) {
            m_items.append({item("flatpak:org.example.Game9", "game", "Game Nine", 1749000000),
                            item("flatpak:org.example.Game10", "game", "Game Ten", 1748000000),
                            item("flatpak:org.example.Game11", "game", "Game Eleven", 1747000000),
                            item("flatpak:org.example.Game12", "game", "Game Twelve", 1746000000),
                            item("flatpak:org.example.Game13", "game", "Game Thirteen", 1745000000),
                            item("flatpak:org.example.Game14", "game", "Game Fourteen", 1744000000),
                            item("flatpak:org.example.Game15", "game", "Game Fifteen", 1743000000),
                            item("flatpak:org.example.Game16", "game", "Game Sixteen", 1742000000)});
        }
        if (versions) {
            LibraryItem usagi = rom("7a00000000000000000000000000000c", "Usagi Story", "psx", "PlayStation", 1, 1);
            usagi.romRegion = QStringLiteral("USA");
            LibraryItem parade = rom("7a00000000000000000000000000000d", "Tin Parade", "psx", "PlayStation", 1, 1);
            parade.romRegion = QStringLiteral("Japan");
            m_unavailable.insert(parade.id);
            m_items.append({rom("7a00000000000000000000000000000a",
                                "Harbour Lights Chronicles - The Long Winter and the Lighthouse Keeper (Europe) (Rev 1)", "psx", "PlayStation", 1, 1),
                            rom("7a00000000000000000000000000000b",
                                "Harbour Lights Chronicles - The Long Winter and the Lighthouse Keeper (Europe) (Rev 2)", "psx", "PlayStation", 1, 1),
                            usagi, parade});
        }
        if (covers) {
            const QString dir = scenario.mid(scenario.indexOf(QLatin1Char(':')) + 1);
            const QList<QPair<const char *, const char *>> art = {
                {"cover", "romcover"}, {"cover", "boxwide"}, {"cover", "boxtall"}, {"cover", "playcover"},
                {"card", "playcard"}, {"tile", "fourthree"}, {"", ""}};
            for (int i = 0; i < m_items.size(); ++i) {
                const auto &[role, file] = art.at(i % art.size());
                if (*role)
                    m_items[i].art.insert(QString::fromLatin1(role), dir + QLatin1Char('/') + QLatin1String(file) + QStringLiteral(".png"));
            }
            m_items.last().art = {{QStringLiteral("cover"), dir + QStringLiteral("/boxsquare.png")}};
            // Two are unavailable, one with a picture and one without.
            m_unavailable.insert(m_items[5].id);
            m_unavailable.insert(m_items[6].id);
            if (home) {
                const qlonglong now = QDateTime::currentSecsSinceEpoch();
                const int days[] = {4, 1, 13, 2};
                for (int n = 0; n < 4; ++n) {
                    LibraryItem &fresh = m_items[m_items.size() - 4 + n];
                    fresh.lastPlayed = 0;
                    fresh.added = now - days[n] * qlonglong(24 * 60 * 60);
                }
            }
            m_items[2].title = QStringLiteral("Portal 2: The Final Hours of the Aperture Science Laboratories");
        }
        // "play": one .play app with every field and the image roles (RUY-852; the real art is on the VM). It
        // has no screenshots, preview or trailer: the mock ships no image or video for them (RUY-886); "playart:<dir>"
        // has them.
        // "playart:<dir>": the same app with real pictures from <dir> (tests and screenshots, RUY-856: logo.png,
        // card/cover/hero/icon from the glow fixtures, the trailer's file does not exist so the trailer cannot play),
        // plus an icon-only .play app and a Flatpak that is not a .play but carries a logo and a trailer key
        // (it must never show a trust badge or a signer).
        const bool playArt = scenario.startsWith(QLatin1String("playart:"));
        if (scenario == QLatin1String("play") || playArt) {
            LibraryItem p = item("flatpak:play.com.example.starhopper", "game", "Star Hopper", 1762100000);
            // Pictures the shell ships (the bundled wallpapers): a mock path must name a file that exists, or the
            // item draws "cannot load" (RUY-886). No preview or trailer: the mock ships no video.
            const QString bundled = QStringLiteral("qrc:/qt/qml/RuyaShell/assets/wallpapers/");
            p.art = {{QStringLiteral("icon"), bundled + QStringLiteral("ember.jpg")},
                     {QStringLiteral("logo"), bundled + QStringLiteral("orchid.jpg")},
                     {QStringLiteral("card"), bundled + QStringLiteral("dusk.jpg")},
                     {QStringLiteral("cover"), bundled + QStringLiteral("lagoon.jpg")},
                     {QStringLiteral("hero"), bundled + QStringLiteral("aurora.jpg")}};
            p.play = true;
            m_versions.insert(p.id, QStringLiteral("1.3.0"));   // build 3, by the Play mock's version rule
            p.genres = {QStringLiteral("platformer"), QStringLiteral("adventure")};
            p.playersMin = 1;
            p.playersMax = 2;
            p.controller = QStringLiteral("full");
            p.ageRating = {{QStringLiteral("violence-cartoon"), QStringLiteral("mild")}};
            p.playTier = QStringLiteral("developer");
            p.playSigner = QStringLiteral("Example Games");
            p.playSignerKeyId = QStringLiteral("0123456789abcdef0123456789abcdef");
            // A Windows game on Proton with a bundled GE-Proton10-9, the version its developer tested, and
            // source "newest": the image's GE-Proton11-13 runs it (RUY-903). Bundled is its own copy, System
            // the image's: what the launcher answers such a package against the pinned runners (RUY-905).
            const LibraryResolution imageProton = resolved("proton-ge GE-Proton11-13", "system", "GE-Proton10-9");
            p.resolution = imageProton;
            m_resolutions[p.id] = {{QStringLiteral("package"), imageProton},
                                   {QStringLiteral("bundled"), resolved("proton-ge GE-Proton10-9", "bundled", "GE-Proton10-9")},
                                   {QStringLiteral("system"), imageProton}};
            if (playArt) {
                const QString dir = scenario.mid(8);
                auto at = [&](const char *name) { return dir + QLatin1Char('/') + QLatin1String(name) + QStringLiteral(".png"); };
                p.art = {{QStringLiteral("icon"), at("green")},
                         {QStringLiteral("logo"), at("logo")},
                         {QStringLiteral("card"), at("playcard")},
                         {QStringLiteral("cover"), at("playcover")},
                         {QStringLiteral("hero"), at("playhero")},
                         {QStringLiteral("trailer"), QStringLiteral("/mock/play/trailer.webm")},
                         {QStringLiteral("poster"), at("pastel")}};
                p.playScreenshots = {at("playhero"), at("playcover"), at("playcard")};
                LibraryItem quiet = item("flatpak:play.com.example.quiet", "game", "Quiet Quest", 1762050000);
                quiet.art = {{QStringLiteral("icon"), at("pastel")}};
                quiet.play = true;
                // A Wine game for the image's runner only, needing Wine 12: the pinned wine-11.0 is too old and
                // there is no bundled copy, so every choice is the package default's refusal.
                quiet.resolution.resolveError = QStringLiteral("The OS runner is wine-11.0, older than the required 12.0.");
                quiet.resolution.resolveCode = QStringLiteral("resolve.system_too_old");
                m_items.append(quiet);
                // A developer package whose trust.json has a key and no name (RUY-1201): Library1 serves no
                // play_signer, so the trust line says "Signed by key ..." and the signer sheet has no name row.
                LibraryItem keyed = item("flatpak:play.com.example.keyed", "game", "Keyed Quest", 0);
                keyed.art = {{QStringLiteral("icon"), at("pastel")}};
                keyed.play = true;
                keyed.playTier = QStringLiteral("developer");
                keyed.playSignerKeyId = QStringLiteral("3f9a41c07be2d6058e21b4a9d0c7f312");
                keyed.resolution = imageProton;
                m_items.append(keyed);
                LibraryItem odd = item("flatpak:org.example.Oddity", "game", "Oddity", 1762000000);
                odd.art = {{QStringLiteral("logo"), at("logo")}, {QStringLiteral("trailer"), QStringLiteral("/mock/play/trailer.webm")}};
                odd.playTier = QStringLiteral("official");      // never shown: `play` is false
                odd.playSigner = QStringLiteral("Not A Signer");
                m_items.append(odd);
            }
            m_items.append(p);
        }
        // "installations": a .play of Turbo Racer next to its Flatpak (RUY-137): two games with one title until the
        // player links them; never played, so the Flatpak one stays Home's hero.
        if (scenario == QLatin1String("installations")) {
            LibraryItem p = item("flatpak:play.com.example.racer", "game", "Turbo Racer", 0);
            p.play = true;
            p.playTier = QStringLiteral("developer");
            p.playSigner = QStringLiteral("Example Games");
            p.playSignerKeyId = QStringLiteral("0123456789abcdef0123456789abcdef");
            p.resolution = resolved("proton-ge GE-Proton11-13", "system", "GE-Proton10-9");
            m_versions.insert(p.id, QStringLiteral("1.4.2"));
            m_items.append(p);
        }
        // "roms": two entries of the ROM collection (RUY-144) beside the default library, nothing played yet (a ROM
        // has no Play, so no last played; the Home row is the fallback, ordered by title, a ROM first): a two-disc
        // PlayStation set (an m3u and two cue/bin discs, five files, ONE item) and a Super Nintendo cartridge whose
        // drive is absent (its installation unavailable).
        const bool playWith = scenario == QLatin1String("playwith");
        if (scenario == QLatin1String("roms") || playWith) {
            m_items.append(rom("0123456789abcdef0123456789abcdef", "Ashen Odyssey", "psx", "PlayStation", 5, 2));
            LibraryItem kart = rom("fedcba9876543210fedcba9876543210", "Cosmic Kart", "snes", "Super Nintendo", 1, 1);
            kart.romRegion = QStringLiteral("Europe");
            m_unavailable.insert(kart.id);
            m_items.append(kart);
        }
        // "playwith": the "roms" scenario and two emulators (RUY-1413): the PlayStation set has two candidates, the
        // cartridge one (the only one, so Play uses it with nothing chosen).
        if (playWith) {
            m_items.append(item("flatpak:org.example.DuckStation", "app", "DuckStation", 0));
            m_items.append(item("flatpak:org.example.Mednafen", "app", "Mednafen", 0));
            m_emulates.insert(QStringLiteral("org.example.DuckStation"), {QStringLiteral("psx")});
            m_emulates.insert(QStringLiteral("org.example.Mednafen"), {QStringLiteral("psx"), QStringLiteral("snes")});
        }
        // "romports": .play ports that need the player's own copy of a game (requires.rom, RUY-1985) beside the
        // default library: Lanternfall DX needs the Mega Drive game Lanternfall, which the collection holds twice (two
        // dumps it accepts, listed in the launcher's pick order, each naming the port back); Pong Remix needs the
        // CHIP-8 game Pong, which the collection does not hold (no match); Tiny Tanks DX has the one dump of Tiny Tanks
        // (a single match) and Blip Quest DX the one dump of Blip Quest whose drive is absent (RUY-1986: the page's other
        // states). Library1 links them by the dumps' SHA-1s; the mock serves the links as given. Lanternfall DX's
        // package labels both of its dumps, the other packages none (ADR-039 amendment 3).
        if (scenario == QLatin1String("romports")) {
            const QString dx = QStringLiteral("flatpak:play.com.example.lanternfalldx");
            LibraryItem europe = rom("1a2b3c4d5e6f708192a3b4c5d6e7f801", "Lanternfall", "megadrive",
                                     "Sega Mega Drive / Genesis", 1, 1);
            europe.romRegion = QStringLiteral("Europe");
            europe.romSize = 1048576;
            europe.romPorts = {dx};
            LibraryItem usa = rom("2b3c4d5e6f708192a3b4c5d6e7f8011a", "Lanternfall", "megadrive",
                                  "Sega Mega Drive / Genesis", 1, 1);
            usa.romRegion = QStringLiteral("USA");
            usa.romSize = 1048576;
            usa.romPorts = {dx};
            LibraryItem port = item("flatpak:play.com.example.lanternfalldx", "game", "Lanternfall DX", 0);
            port.play = true;
            port.requiresRom = true;
            port.playRomSystem = QStringLiteral("megadrive");
            port.playRomSystemName = QStringLiteral("Sega Mega Drive / Genesis");
            port.playRomName = QStringLiteral("Lanternfall");
            port.playRomSize = 1048576;
            port.playRomMatches = {europe.id, usa.id};
            port.playRomMatchLabels = {{europe.id, QStringLiteral("Europe, Rev 1")},
                                       {usa.id, QStringLiteral("USA, Rev 2")}};
            // The newest on Home (last played), so its hero is the port that needs a copy (RUY-1986).
            LibraryItem pong = item("flatpak:play.com.example.pongremix", "game", "Pong Remix", 1770000000);
            pong.play = true;
            pong.requiresRom = true;
            pong.playRomSystem = QStringLiteral("chip8");
            pong.playRomSystemName = QStringLiteral("CHIP-8");
            pong.playRomName = QStringLiteral("Pong");
            LibraryItem tanks = rom("3c4d5e6f708192a3b4c5d6e7f8011a2b", "Tiny Tanks", "megadrive",
                                    "Sega Mega Drive / Genesis", 1, 1);
            tanks.romRegion = QStringLiteral("Japan");
            tanks.romSize = 524288;
            tanks.romPorts = {QStringLiteral("flatpak:play.com.example.tinytanksdx")};
            LibraryItem tanksPort = item("flatpak:play.com.example.tinytanksdx", "game", "Tiny Tanks DX", 0);
            tanksPort.play = true;
            tanksPort.requiresRom = true;
            tanksPort.playRomSystem = QStringLiteral("megadrive");
            tanksPort.playRomSystemName = QStringLiteral("Sega Mega Drive / Genesis");
            tanksPort.playRomName = QStringLiteral("Tiny Tanks");
            tanksPort.playRomSize = 524288;
            tanksPort.playRomMatches = {tanks.id};
            LibraryItem blip = rom("4d5e6f708192a3b4c5d6e7f8011a2b3c", "Blip Quest", "snes", "Super Nintendo", 1, 1);
            blip.romRegion = QStringLiteral("USA");
            blip.romSize = 2097152;
            blip.romPorts = {QStringLiteral("flatpak:play.com.example.blipquestdx")};
            m_unavailable.insert(blip.id);
            LibraryItem blipPort = item("flatpak:play.com.example.blipquestdx", "game", "Blip Quest DX", 0);
            blipPort.play = true;
            blipPort.requiresRom = true;
            blipPort.playRomSystem = QStringLiteral("snes");
            blipPort.playRomSystemName = QStringLiteral("Super Nintendo");
            blipPort.playRomName = QStringLiteral("Blip Quest");
            blipPort.playRomSize = 2097152;
            blipPort.playRomMatches = {blip.id};
            // Signed by a developer: the page has its trust row (the guest's focus starts on it).
            for (LibraryItem *p : {&port, &pong, &tanksPort, &blipPort}) {
                p->playTier = QStringLiteral("developer");
                p->playSigner = QStringLiteral("Example Games");
                p->playSignerKeyId = QStringLiteral("0123456789abcdef0123456789abcdef");
            }
            m_items.append({port, pong, europe, usa, tanksPort, tanks, blipPort, blip});
        }
        // "chess": Open Chess, installed with an update in the Store's mock, is in the library too (the game page's
        // update state, RUY-524).
        if (scenario == QLatin1String("chess"))
            m_items.append(item("flatpak:org.example.Chess", "game", "Open Chess", 1761900000));
        // "artroles:<dir>": two Flatpak games that carry one art role besides the icon, a card and a cover
        // (RUY-873: every surface must show them, not the generated art). Newest first, so Home's hero starts on them.
        if (scenario.startsWith(QLatin1String("artroles:"))) {
            const QString dir = scenario.mid(9);
            auto at = [&](const char *name) { return dir + QLatin1Char('/') + QLatin1String(name) + QStringLiteral(".png"); };
            LibraryItem cardOnly = item("flatpak:org.example.CardOnly", "game", "Card Only", 1762300000);
            cardOnly.art = {{QStringLiteral("icon"), at("pastel")}, {QStringLiteral("card"), at("playcard")}};
            LibraryItem coverOnly = item("flatpak:org.example.CoverOnly", "game", "Cover Only", 1762200000);
            coverOnly.art = {{QStringLiteral("icon"), at("pastel")}, {QStringLiteral("cover"), at("playcover")}};
            m_items.append(cardOnly);
            m_items.append(coverOnly);
        }
        // "romart:<dir>": the default library and one ROM entry with a portrait cover, 683 x 1024 as <dir>/romcover.png, no
        // picture behind it (tests and screenshots, RUY-1823): a surface wider than 0.75 x its aspect draws the cover fitted,
        // not cropped (04 §5.4). Nothing is played yet, so the ROM is the first of Home's row and its hero.
        // "romsnaps:<dir>" (RUY-1952): that ROM with a snap (<dir>/snapscene.png), one with a title picture only
        // (<dir>/titlescene.png), and one with neither, in this order in Home's row.
        const bool romSnaps = scenario.startsWith(QLatin1String("romsnaps:"));
        const bool romArt = romSnaps || scenario.startsWith(QLatin1String("romart:"));
        if (romArt) {
            const QString dir = scenario.mid(scenario.indexOf(QLatin1Char(':')) + 1);
            const QString cover = dir + QStringLiteral("/romcover.png");
            LibraryItem first = rom("0123456789abcdef0123456789abcdef", "Ashen Odyssey", "psx", "PlayStation", 5, 2);
            first.art = {{QStringLiteral("cover"), cover}};
            if (romSnaps) {
                first.art.insert(QStringLiteral("snap"), dir + QStringLiteral("/snapscene.png"));
                LibraryItem title = rom("1123456789abcdef0123456789abcdef", "Brass Canyon", "gb", "Game Boy", 1, 1);
                title.art = {{QStringLiteral("cover"), cover}, {QStringLiteral("title"), dir + QStringLiteral("/titlescene.png")}};
                LibraryItem neither = rom("2123456789abcdef0123456789abcdef", "Cobalt Drift", "snes", "Super Nintendo", 1, 1);
                neither.art = {{QStringLiteral("cover"), cover}};
                m_items.append({title, neither});
            }
            m_items.append(first);
        }
        if (withArt) {
            const QString dir = scenario.mid(4);
            for (int i = 0; i < m_items.size(); ++i) {
                m_items[i].art.insert(QStringLiteral("hero"), mockArtPath(dir, i)); // Home's hero takes no tile (RUY-2154)
                m_items[i].art.insert(QStringLiteral("tile"), mockArtPath(dir, i));
                m_items[i].art.insert(QStringLiteral("icon"), mockArtPath(dir, i));
            }
        }
        // "unplayed": all installed, nothing started yet (a fresh image, Home's fallback row); "roms" too.
        if (scenario == QLatin1String("unplayed") || scenario == QLatin1String("roms") || playWith || romArt) {
            for (LibraryItem &i : m_items)
                i.lastPlayed = 0;
        }
        // "collection": 2,000 games, the default eight and ROMs on 24 systems (RUY-1913: the filters of a large library, a long
        // System list), three of them with letters a search and an order have to know.
        if (scenario == QLatin1String("collection")) {
            const char *const systems[] = {
                "Atari 2600", "Atari 7800", "ColecoVision", "Dreamcast", "Game Boy", "Game Boy Advance", "Game Boy Color", "GameCube",
                "Game Gear", "Intellivision", "Master System", "Mega Drive", "Neo Geo Pocket", "NES", "Nintendo 64", "Nintendo DS",
                "PC Engine", "PlayStation", "PlayStation 2", "PSP", "Saturn", "Super Nintendo Entertainment System", "Wii", "WonderSwan"};
            const char *const named[] = {"Çay Bahçesi", "İstanbul Yolu", "Zürich Nights"};
            for (int n = 0; m_items.size() < 2002; ++n) {
                const int system = n % int(std::size(systems));
                const QByteArray title = n < int(std::size(named)) ? QByteArray(named[n]) : "Cartridge " + QByteArray::number(n).rightJustified(4, '0');
                m_items.append(rom(("c" + QByteArray::number(n, 16).rightJustified(31, '0')).constData(), title.constData(),
                                   ("sys" + QByteArray::number(system)).constData(), systems[system], 1, 1));
            }
        }
        // "steamonly": what a player without a single Flatpak app has.
        if (scenario == QLatin1String("steamonly"))
            m_items.removeIf([](const LibraryItem &i) { return i.source != QLatin1String("steam"); });
        // The scenario's times are the play record's; Library1 knows Steam's only.
        for (LibraryItem &i : m_items) {
            if (i.source != QLatin1String("steam") && i.lastPlayed > 0)
                m_playRecord.insert(i.id, std::exchange(i.lastPlayed, 0));
        }
        std::sort(m_items.begin(), m_items.end(), before);
    }
    emit itemsChanged();
}

void MockLibraryBackend::removeItem(const QString &id)
{
    m_items.removeIf([&](const LibraryItem &i) { return i.id == id; });
    static const QString flatpak = QStringLiteral("flatpak:");
    if (id.startsWith(flatpak))
        forgetApp(id, id.mid(flatpak.size()));
    emit itemsChanged();
    listImageApps(); // InstalledAppsChanged
}

void MockLibraryBackend::forgetApp(const QString &id, const QString &app)
{
    for (QMap<QString, QString> &runners : m_choices)
        runners.remove(id);
    for (QMap<QString, QString> &controllers : m_controllers)
        controllers.remove(id);
    auto forgetPlayWith = [&](QMap<QString, QString> &layer) {
        layer.removeIf([&](const auto &choice) { return choice.value() == app; });
    };
    for (QMap<QString, QString> &layer : m_playWith)
        forgetPlayWith(layer);
    forgetPlayWith(m_playWithAll);
    // While the links still say which game the app was in.
    const QStringList homes = m_homes.keys();
    for (const QString &profile : homes)
        settleHome(profile);
    for (auto links = m_links.begin(); links != m_links.end(); ++links) {
        QMap<QString, QString> &preferred = m_preferred[links.key()];
        QMap<QString, QStringList> left;
        for (auto link = links->cbegin(); link != links->cend(); ++link) {
            QStringList ids = QStringList{link.key()} + link.value();
            const QString used = preferred.take(link.key());
            ids.removeAll(id);
            if (ids.isEmpty())
                continue;
            // The next linked installation is the anchor when the anchor went.
            const QString anchor = ids.takeFirst();
            if (!used.isEmpty())
                preferred.insert(anchor, used);
            if (!ids.isEmpty())
                left.insert(anchor, ids);
        }
        *links = left;
    }
    for (QMap<QString, QString> &preferred : m_preferred)
        preferred.removeIf([&](const auto &choice) { return choice.key() == id || choice.value() == id; });
}

void MockLibraryBackend::setRomMatches(const QString &port, const QStringList &matches, const QVariantMap &labels)
{
    for (LibraryItem &i : m_items) {
        if (i.id != port)
            continue;
        i.playRomMatches = matches;
        for (auto it = labels.cbegin(); it != labels.cend(); ++it)
            i.playRomMatchLabels.insert(it.key(), it.value().toString());
        // As Library1: a label only for a match.
        i.playRomMatchLabels.removeIf([&](const auto &label) { return !matches.contains(label.key()); });
    }
    emit itemsChanged();
}

void MockLibraryBackend::setRomName(const QString &port, const QString &name)
{
    for (LibraryItem &i : m_items) {
        if (i.id == port)
            i.playRomName = name;
    }
    emit itemsChanged();
}

void MockLibraryBackend::setRomPlace(const QStringList &roms, const QString &location, bool available)
{
    for (const QString &id : roms) {
        m_places.insert(id, location);
        if (available)
            m_unavailable.remove(id);
        else
            m_unavailable.insert(id);
    }
    emit itemsChanged();
}

void MockLibraryBackend::addRom(const QString &id, const QString &title, const QString &system, const QString &sha1,
                                bool available)
{
    LibraryItem entry = rom("", "", "", "", 1, 1);
    entry.id = id;
    entry.title = title;
    entry.romSystem = system;
    entry.romSystemName = system;
    m_items.append(entry);
    std::sort(m_items.begin(), m_items.end(), before);
    m_romSha1.insert(id, sha1);
    if (!available)
        m_unavailable.insert(id);
    emit itemsChanged();
}

void MockLibraryBackend::setCollectionRead(bool read)
{
    m_collectionRead = read;
    for (LibraryItem &i : m_items)
        i.playRomMatchesKnown = read;
    emit itemsChanged();
}

void MockLibraryBackend::matchRom(const QString &system, const QStringList &sha1s)
{
    matchRomDelayed(system, sha1s, 0);
}

void MockLibraryBackend::matchRomDelayed(const QString &system, const QStringList &sha1s, int ms)
{
    const quint64 request = beginMatchRequest();
    QStringList entries;
    for (const QString &sha1 : sha1s) {
        QStringList ofDump;
        for (const LibraryItem &i : m_items) {
            if (i.romSystem == system && m_romSha1.value(i.id) == sha1)
                ofDump.append(i.id);
        }
        ofDump.sort();
        entries += ofDump;
    }
    const QString status = m_collectionRead ? QStringLiteral("ok") : QStringLiteral("failed");
    if (!m_collectionRead)
        entries.clear();
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, system, sha1s, status, entries] {
        --m_pending;
        deliverMatch(request, system, sha1s, status, entries);
    });
}

void MockLibraryBackend::listItems(const QString &profile)
{
    if (m_holdList)
        beginListRequest();         // sent, and never answered
    else
        listItemsDelayed(profile, 0);
}

void MockLibraryBackend::holdFirstRead(const QString &profile, bool hold)
{
    if (hold)
        m_heldReads.insert(profile);
    else if (m_heldReads.remove(profile))
        emit itemsChanged();
}

void MockLibraryBackend::failFirstRead(const QString &profile)
{
    m_failedReads.insert(profile);
    m_heldReads.remove(profile);
    emit itemsChanged();
}

QList<LibraryItem> MockLibraryBackend::installationsOf(const QString &profile) const
{
    if (hasSteamGames(profile) && !m_heldReads.contains(profile) && !m_failedReads.contains(profile))
        return m_items;
    QList<LibraryItem> out;
    for (const LibraryItem &i : m_items) {
        if (i.source != QLatin1String("steam"))
            out.append(i);
    }
    return out;
}

QList<LibraryItem> MockLibraryBackend::gamesOf(const QString &profile) const
{
    const QList<LibraryItem> installs = installationsOf(profile);
    QSet<QString> here;
    for (const LibraryItem &i : installs)
        here.insert(i.id);
    // Each link's installations that are here are one game, under the first of them (its anchor while it is
    // installed).
    QMap<QString, QString> gameOf;
    if (!m_sameKey.isEmpty() && std::all_of(m_sameKey.cbegin(), m_sameKey.cend(), [&](const QString &id) { return here.contains(id); })) {
        for (const QString &id : m_sameKey)
            gameOf.insert(id, m_sameKey.constFirst());
    }
    const QMap<QString, QStringList> links = m_links.value(profile);
    for (auto it = links.constBegin(); it != links.constEnd(); ++it) {
        QStringList ids;
        for (const QString &id : QStringList{it.key()} + it.value()) {
            if (here.contains(id))
                ids.append(id);
        }
        if (ids.size() < 2)
            continue;
        for (const QString &id : std::as_const(ids))
            gameOf.insert(id, ids.constFirst());
    }
    QMap<QString, QList<LibraryItem>> groups;
    for (const LibraryItem &i : installs)
        groups[gameOf.value(i.id, i.id)].append(i);
    const QMap<QString, QString> chosen = m_preferred.value(profile);
    QList<LibraryItem> games;
    for (auto it = groups.begin(); it != groups.end(); ++it) {
        QList<LibraryItem> members = it.value();
        std::sort(members.begin(), members.end(), [](const LibraryItem &a, const LibraryItem &b) {
            return rank(a) != rank(b) ? rank(a) < rank(b) : a.id < b.id;
        });
        int preferred = 0;
        for (int n = 0; n < members.size(); ++n) {
            if (members.at(n).id == chosen.value(it.key()))
                preferred = n;
        }
        LibraryItem game = members.at(preferred);
        game.controllerChoice = !controllerPadsOfKind(game).isEmpty();
        game.windows = game.controllerChoice && isWindows(game);
        game.runsGames = game.controllerChoice && !game.play && !m_emulates.value(game.id.mid(game.id.indexOf(u':') + 1)).isEmpty();
        game.id = it.key();
        game.confidence = members.size() < 2 ? QStringLiteral("single")
            : m_sameKey.contains(it.key()) ? QStringLiteral("id") : QStringLiteral("confirmed");
        for (int n = 0; n < members.size(); ++n) {
            const LibraryItem &m = members.at(n);
            game.lastPlayed = std::max(game.lastPlayed, m.lastPlayed);
            game.added = std::max(game.added, m.added);
            LibraryInstallation i;
            i.id = m.id;
            i.source = m.source;
            i.launch = m.launch;
            i.play = m.play;
            i.runner = m.resolution.runner;
            i.version = m_versions.value(m.id);
            i.available = !m_unavailable.contains(m.id);
            i.preferred = n == preferred;
            if (m.source == QLatin1String("rom"))
                i.location = m_places.value(m.id, i.available ? QStringLiteral("internal") : MockDrive);
            game.installations.append(i);
        }
        games.append(game);
    }
    std::sort(games.begin(), games.end(), before);
    QHash<QString, QStringList> sameTitle;
    for (const LibraryItem &g : std::as_const(games))
        sameTitle[titleKey(g.title)].append(g.id);
    for (LibraryItem &g : games) {
        const QString key = titleKey(g.title);
        if (key.isEmpty())
            continue;
        g.suggestions = sameTitle.value(key);
        g.suggestions.removeAll(g.id);
    }
    return games;
}

void MockLibraryBackend::answerInstallationCall(const QString &profile, const QString &call, const QString &status, bool changed)
{
    if (changed)
        emit itemsChanged();
    QTimer::singleShot(0, this, [this, profile, call, status] { emit installationCallFinished(profile, call, status); });
}

void MockLibraryBackend::linkInstallations(const QString &profile, const QString &a, const QString &b)
{
    const QString call = QStringLiteral("LinkInstallations");
    if (m_failingInstallation.contains(call))
        return answerInstallationCall(profile, call, QStringLiteral("failed"), false);
    if (!validProfileId(profile) || a == b)
        return answerInstallationCall(profile, call, QStringLiteral("invalid"), false);
    const QList<LibraryItem> games = gamesOf(profile);
    const LibraryItem *ga = gameHolding(games, a);
    const LibraryItem *gb = gameHolding(games, b);
    if (!ga || !gb)
        return answerInstallationCall(profile, call, QStringLiteral("unknown"), false);
    settleHome(profile);
    if (ga->id == gb->id)
        return answerInstallationCall(profile, call, QStringLiteral("ok"), false);
    // The game of b joins the game of a, as Library1 does: one link under a's game id.
    QMap<QString, QStringList> &links = m_links[profile];
    QStringList members = links.take(ga->id);
    members.append(gb->id);
    members.append(links.take(gb->id));
    members.removeDuplicates();
    members.removeAll(ga->id);
    links.insert(ga->id, members);
    m_preferred[profile].remove(gb->id);
    // As Library1: the link keeps the installation Play used for a's game.
    if (!m_preferred.value(profile).contains(ga->id))
        m_preferred[profile].insert(ga->id, ga->preferredInstallation());
    answerInstallationCall(profile, call, QStringLiteral("ok"), true);
}

void MockLibraryBackend::unlinkInstallation(const QString &profile, const QString &installation)
{
    const QString call = QStringLiteral("UnlinkInstallation");
    if (m_failingInstallation.contains(call))
        return answerInstallationCall(profile, call, QStringLiteral("failed"), false);
    if (!validProfileId(profile))
        return answerInstallationCall(profile, call, QStringLiteral("invalid"), false);
    const QList<LibraryItem> games = gamesOf(profile);
    const LibraryItem *game = gameHolding(games, installation);
    if (!game)
        return answerInstallationCall(profile, call, QStringLiteral("unknown"), false);
    const QString gameId = game->id;
    QMap<QString, QStringList> &links = m_links[profile];
    for (auto it = links.begin(); it != links.end(); ++it) {
        if (it.value().contains(installation)) {
            settleHome(profile);
            it.value().removeAll(installation);
            // As Library1: the preference goes with the installation it named, or when one is left.
            const bool alone = it.value().isEmpty();
            if (alone)
                links.erase(it);
            if (alone || m_preferred.value(profile).value(gameId) == installation)
                m_preferred[profile].remove(gameId);
            return answerInstallationCall(profile, call, QStringLiteral("ok"), true);
        }
    }
    // The mock's shell rows never separate a game's own installation (its anchor): nothing else to undo.
    answerInstallationCall(profile, call, QStringLiteral("invalid"), false);
}

void MockLibraryBackend::setPreferredInstallation(const QString &profile, const QString &game, const QString &installation)
{
    const QString call = QStringLiteral("SetPreferredInstallation");
    if (m_failingInstallation.contains(call))
        return answerInstallationCall(profile, call, QStringLiteral("failed"), false);
    if (!validProfileId(profile))
        return answerInstallationCall(profile, call, QStringLiteral("invalid"), false);
    const QList<LibraryItem> games = gamesOf(profile);
    const auto g = std::find_if(games.cbegin(), games.cend(), [&](const LibraryItem &i) { return i.id == game; });
    const LibraryItem *holder = gameHolding(games, installation);
    if (g == games.cend() || !holder)
        return answerInstallationCall(profile, call, QStringLiteral("unknown"), false);
    if (holder->id != game)
        return answerInstallationCall(profile, call, QStringLiteral("invalid"), false);
    settleHome(profile);
    const bool changed = m_preferred.value(profile).value(game) != installation;
    m_preferred[profile].insert(game, installation);
    answerInstallationCall(profile, call, QStringLiteral("ok"), changed);
}

const LibraryItem *MockLibraryBackend::romItem(const QString &item) const
{
    const auto found = std::find_if(m_items.cbegin(), m_items.cend(), [&](const LibraryItem &i) {
        return i.id == item && i.source == QLatin1String("rom");
    });
    return found != m_items.cend() ? &*found : nullptr;
}

QString MockLibraryBackend::romSystemOf(const QString &item) const
{
    const LibraryItem *rom = romItem(item);
    return rom ? rom->romSystem : QString();
}

QList<LibraryCandidate> MockLibraryBackend::candidatesFor(const QString &item) const
{
    const QString system = playWithSystemOf(item);
    const LibraryItem *rom = romItem(item);         // none for a system key: a port plays one game
    QList<LibraryCandidate> out;
    for (const LibraryItem &i : m_items) {
        const QString app = i.id.mid(QStringLiteral("flatpak:").size());
        const bool port = rom && rom->romPorts.contains(i.id);
        // A package that needs a ROM is never one for a system, whatever it declares (Library1).
        const bool ofSystem = !i.requiresRom && m_emulates.value(app).contains(system);
        if (i.source != QLatin1String("flatpak") || (!port && !ofSystem))
            continue;
        LibraryCandidate c;
        c.app = app;
        c.name = i.title;
        if (port)
            c.kind = LibraryCandidate::Port;
        out.append(c);
    }
    std::sort(out.begin(), out.end(), [](const LibraryCandidate &a, const LibraryCandidate &b) {
        if (a.kind != b.kind)
            return b.kind == LibraryCandidate::Port;
        const int t = a.name.compare(b.name, Qt::CaseInsensitive);
        return t != 0 ? t < 0 : a.app < b.app;
    });
    return out;
}

bool MockLibraryBackend::knownSystem(const QString &system) const
{
    // "all" and "manage" are no systems (ruya_ids::valid_system_id).
    if (system == QLatin1String("all") || system == QLatin1String("manage"))
        return false;
    for (const LibraryItem &i : m_items) {
        if (i.source == QLatin1String("rom") && i.romSystem == system)
            return true;
    }
    for (const QStringList &systems : m_emulates) {
        if (systems.contains(system))
            return true;
    }
    return false;
}

static bool holdsApp(const QList<LibraryCandidate> &candidates, const QString &app)
{
    return std::any_of(candidates.cbegin(), candidates.cend(), [&](const LibraryCandidate &c) { return c.app == app; });
}

QPair<QString, QString> MockLibraryBackend::resolvePlayWith(const QString &profile, const QString &item,
                                                            const QString &system,
                                                            const QList<LibraryCandidate> &candidates,
                                                            bool systemOnly) const
{
    // A system key names only an app that plays the system, never a port.
    QList<LibraryCandidate> ofSystem = candidates;
    ofSystem.removeIf([](const LibraryCandidate &c) { return c.kind == LibraryCandidate::Port; });
    const QMap<QString, QString> mine = m_playWith.value(profile);
    const QString itemKey = QStringLiteral("item:") + item;
    const QString systemKey = QStringLiteral("system:") + system;
    struct Step { QString app; QString origin; const QList<LibraryCandidate> &among; };
    const Step steps[] = {
        {systemOnly ? QString() : m_playWithAll.value(itemKey), QStringLiteral("item_all"), candidates},
        {systemOnly ? QString() : mine.value(itemKey), QStringLiteral("item"), candidates},
        {m_playWithAll.value(systemKey), QStringLiteral("system_all"), ofSystem},
        {mine.value(systemKey), QStringLiteral("system"), ofSystem},
    };
    for (const Step &step : steps) {
        if (!step.app.isEmpty() && holdsApp(step.among, step.app))
            return {step.app, step.origin};
    }
    const QList<LibraryCandidate> &left = systemOnly ? ofSystem : candidates;
    if (left.size() == 1)
        return {left.constFirst().app, QStringLiteral("only")};
    return {};
}

QString MockLibraryBackend::playWithStatus(const QString &profile, const QString &item) const
{
    static const QRegularExpression romId(QRegularExpression::anchoredPattern(QStringLiteral("rom:[0-9a-f]{32}")));
    if (m_failing.contains(QLatin1String("playwith")))
        return QStringLiteral("failed");
    if (!validProfileId(profile))
        return QStringLiteral("invalid");
    // "system:<id>" asks about the system's default; one systems.toml (here: the mock's emulators and ROMs) does not
    // name is "invalid".
    const QRegularExpressionMatch bySystem = systemKeyPattern().match(item);
    if (bySystem.hasMatch())
        return knownSystem(bySystem.captured(1)) ? QStringLiteral("ok") : QStringLiteral("invalid");
    if (!romId.match(item).hasMatch())
        return QStringLiteral("invalid");
    return romSystemOf(item).isEmpty() ? QStringLiteral("unknown") : QStringLiteral("ok");
}

QString MockLibraryBackend::playWithSystemOf(const QString &item) const
{
    const QRegularExpressionMatch bySystem = systemKeyPattern().match(item);
    return bySystem.hasMatch() ? bySystem.captured(1) : romSystemOf(item);
}

PlayWithAnswer MockLibraryBackend::playWithAnswer(const QString &profile, const QString &item) const
{
    PlayWithAnswer answer;
    answer.status = playWithStatus(profile, item);
    if (answer.status == QLatin1String("ok")) {
        const QString system = playWithSystemOf(item);
        const QPair<QString, QString> found =
            resolvePlayWith(profile, item, system, candidatesFor(item), systemKeyPattern().match(item).hasMatch());
        answer.app = found.first;
        answer.origin = found.second;
        if (answer.app.isEmpty())
            answer.status = QStringLiteral("no_app");
    }
    return answer;
}

void MockLibraryBackend::playWith(const QString &profile, const QString &item)
{
    const PlayWithAnswer answer = playWithAnswer(profile, item);
    QTimer::singleShot(m_playWithDelayMs, this, [this, profile, item, answer] {
        emit playWithAnswered(profile, item, answer.status, answer.app, answer.origin);
    });
}

void MockLibraryBackend::addEmulator(const QString &appId, const QString &name, const QStringList &systems)
{
    const QString id = QStringLiteral("flatpak:") + appId;
    if (std::none_of(m_items.cbegin(), m_items.cend(), [&](const LibraryItem &i) { return i.id == id; })) {
        LibraryItem emulator = item("", "app", "", 0);
        emulator.id = id;
        emulator.launch = id;
        emulator.title = name;
        m_items.append(emulator);
        std::sort(m_items.begin(), m_items.end(), before);
    }
    m_emulates.insert(appId, systems);
    emit itemsChanged();
}

void MockLibraryBackend::playWithCandidates(const QString &profile, const QString &item)
{
    const QString status = playWithStatus(profile, item);
    QList<LibraryCandidate> candidates;
    if (status == QLatin1String("ok")) {
        const QString system = playWithSystemOf(item);
        candidates = candidatesFor(item);
        // For a system key the one `chosen` is the default (Library1 Candidate record).
        const bool ofSystem = systemKeyPattern().match(item).hasMatch();
        const QString chosen = resolvePlayWith(profile, item, system, candidates, ofSystem).first;
        const QPair<QString, QString> byDefault = resolvePlayWith(profile, item, system, candidates, true);
        for (LibraryCandidate &c : candidates) {
            c.chosen = c.app == chosen;
            c.isDefault = !byDefault.first.isEmpty() && c.app == byDefault.first;
            // Only the default's record says where it comes from.
            if (c.isDefault)
                c.origin = byDefault.second;
        }
    }
    QTimer::singleShot(0, this, [this, profile, item, status, candidates] {
        emit playWithCandidatesListed(profile, item, status, candidates);
    });
}

void MockLibraryBackend::setPlayWith(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                                      quint64 call)
{
    // Library1's checks in its order: the profile, the key's grammar, its system (or its game), the app, the guest rule.
    static const QRegularExpression itemKey(QRegularExpression::anchoredPattern(QStringLiteral("item:(rom:[0-9a-f]{32})")));
    const QRegularExpressionMatch bySystem = systemKeyPattern().match(key);
    const QRegularExpressionMatch byItem = itemKey.match(key);
    QString status = QStringLiteral("ok");
    if (!validProfileId(profile) || (!bySystem.hasMatch() && !byItem.hasMatch())) {
        status = QStringLiteral("invalid");
    } else if (bySystem.hasMatch()) {
        if (!knownSystem(bySystem.captured(1)))
            status = QStringLiteral("invalid");
    } else if (!app.isEmpty() && !romItem(byItem.captured(1))) {
        status = QStringLiteral("unknown");
    }
    if (status == QLatin1String("ok") && !app.isEmpty()
        && !holdsApp(candidatesFor(bySystem.hasMatch() ? key : byItem.captured(1)), app))
        status = QStringLiteral("invalid");
    if (status == QLatin1String("ok") && allProfiles && m_temporaryGuests.contains(profile))
        status = QStringLiteral("not_allowed");
    if (m_failing.contains(QLatin1String("setplaywith")))
        status = QStringLiteral("failed");
    if (status == QLatin1String("ok")) {
        QMap<QString, QString> &layer = allProfiles ? m_playWithAll : m_playWith[profile];
        if (app.isEmpty())
            layer.remove(key);
        else
            layer.insert(key, app);
    }
    QTimer::singleShot(m_playWithSetDelayMs, this, [this, profile, key, app, allProfiles, status, call] {
        emit playWithSet(profile, key, app, allProfiles, status, call);
    });
}

void MockLibraryBackend::listItemsDelayed(const QString &profile, int ms)
{
    const quint64 request = beginListRequest();
    QString status = m_heldReads.contains(profile) ? QStringLiteral("reading") : QStringLiteral("ok");
    QList<LibraryItem> snapshot;
    if (profile.isEmpty() || validProfileId(profile))
        snapshot = gamesOf(profile);
    else
        status = QStringLiteral("invalid");
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, profile, status, snapshot] {
        --m_pending;
        if (m_failList)
            deliverList(request, profile, QStringLiteral("failed"), {});
        else
            deliverList(request, profile, status, snapshot);
    });
}

MockHomeLayout::Holders MockLibraryBackend::homeHolders(const QString &profile) const
{
    MockHomeLayout::Holders holders;
    const QList<LibraryItem> games = gamesOf(profile);
    for (const LibraryItem &g : games) {
        for (const LibraryInstallation &i : g.installations)
            holders.insert(i.id, {g.id, g.preferredInstallation(), true});
    }
    // An installation that is not here is still the game's its link names.
    const QMap<QString, QStringList> links = m_links.value(profile);
    for (auto it = links.constBegin(); it != links.constEnd(); ++it) {
        const QStringList ids = QStringList{it.key()} + it.value();
        const auto here = std::find_if(ids.cbegin(), ids.cend(), [&](const QString &id) { return holders.value(id).listed; });
        if (here == ids.cend())
            continue;
        MockHomeLayout::Holder game = holders.value(*here);
        game.listed = false;
        for (const QString &id : ids) {
            if (!holders.contains(id))
                holders.insert(id, game);
        }
    }
    return holders;
}

void MockLibraryBackend::settleHome(const QString &profile)
{
    if (const auto home = m_homes.find(profile); home != m_homes.end())
        home->settle(homeHolders(profile));
}

void MockLibraryBackend::getHome(const QString &profile)
{
    if (m_holdHome)
        beginHomeRequest();         // sent, and never answered
    else
        getHomeDelayed(profile, 0);
}

void MockLibraryBackend::getHomeDelayed(const QString &profile, int ms)
{
    const quint64 request = beginHomeRequest();
    QString status = QStringLiteral("ok");
    LibraryHome home;
    if (m_failingHome.contains(QLatin1String("GetHome")))
        status = QStringLiteral("failed");
    else if (!validProfileId(profile))
        status = QStringLiteral("invalid");
    else
        home = m_homes.value(profile).home(homeHolders(profile));
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, profile, status, home] {
        --m_pending;
        deliverHome(request, profile, status, home);
    });
}

void MockLibraryBackend::changeHome(const QString &profile, const QString &call, const QString &target, bool hidden,
                                    const std::function<QString(MockHomeLayout &, const MockHomeLayout::Holders &)> &change)
{
    QString status = QStringLiteral("failed");
    if (!m_failingHome.contains(call)) {
        status = QStringLiteral("invalid");
        if (validProfileId(profile)) {
            const MockHomeLayout::Holders holders = homeHolders(profile);
            MockHomeLayout layout = m_homes.value(profile);
            const LibraryHome before = layout.home(holders);
            layout.settle(holders);
            status = change(layout, holders);
            if (status == QLatin1String("ok")) {
                m_homes.insert(profile, layout);
                if (!(layout.home(holders) == before))
                    QTimer::singleShot(0, this, [this, profile] { emit homeChanged(profile); });
            }
        }
    }
    QTimer::singleShot(0, this, [this, profile, call, target, status, hidden] {
        emit homeCallFinished(profile, call, target, status, hidden);
    });
}

void MockLibraryBackend::setHomeRows(const QString &profile, const QList<LibraryHomeRow> &rows)
{
    m_homes[profile].setRows(rows);
    emit homeChanged(profile);
}

void MockLibraryBackend::setHomeRowHidden(const QString &profile, const QString &row, bool hidden)
{
    changeHome(profile, QStringLiteral("SetHomeRowHidden"), row, hidden,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &) { return home.setRowHidden(row, hidden); });
}

void MockLibraryBackend::moveHomeRow(const QString &profile, const QString &row, uint index)
{
    changeHome(profile, QStringLiteral("MoveHomeRow"), row, false,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &) { return home.moveRow(row, index); });
}

void MockLibraryBackend::pinItem(const QString &profile, const QString &item)
{
    changeHome(profile, QStringLiteral("PinItem"), item, false,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &seen) { return home.pin(item, seen); });
}

void MockLibraryBackend::unpinItem(const QString &profile, const QString &item)
{
    changeHome(profile, QStringLiteral("UnpinItem"), item, false,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &seen) { return home.unpin(item, seen); });
}

void MockLibraryBackend::movePin(const QString &profile, const QString &item, uint index)
{
    changeHome(profile, QStringLiteral("MovePin"), item, false,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &seen) { return home.movePin(item, index, seen); });
}

void MockLibraryBackend::setItemHidden(const QString &profile, const QString &item, bool hidden)
{
    changeHome(profile, QStringLiteral("SetItemHidden"), item, hidden,
               [&](MockHomeLayout &home, const MockHomeLayout::Holders &seen) { return home.setItemHidden(item, hidden, seen); });
}

namespace {
// ruya-library's bounds of a view (views.rs); api/cases/library-views.json holds both to them.
bool validView(const QString &page, const LibraryView &view)
{
    const auto validList = [](const QStringList &list, int most) {
        static const QRegularExpression value(QStringLiteral("\\A[a-z0-9_-]{1,32}\\z"));
        return list.size() <= most && QSet<QString>(list.cbegin(), list.cend()).size() == list.size()
            && std::all_of(list.cbegin(), list.cend(), [&](const QString &v) { return value.match(v).hasMatch(); });
    };
    const QList<uint> query = view.query.toUcs4();
    const auto isControl = [](uint c) { return QChar::category(c) == QChar::Other_Control; };
    return QStringList{QStringLiteral("games"), QStringLiteral("apps")}.contains(page)
        && validList(view.source, 8) && validList(view.system, 256)
        && query.size() <= 100 && std::none_of(query.cbegin(), query.cend(), isControl)
        && QStringList{QStringLiteral("played"), QStringLiteral("name"), QStringLiteral("added")}.contains(view.sort)
        && QStringList{QStringLiteral("medium"), QStringLiteral("small")}.contains(view.size);
}
}

void MockLibraryBackend::getViews(const QString &profile)
{
    if (m_holdViews)
        beginViewsRequest();        // sent, and never answered
    else
        getViewsDelayed(profile, 0);
}

void MockLibraryBackend::getViewsDelayed(const QString &profile, int ms)
{
    const quint64 request = beginViewsRequest();
    const QString status = m_failingViews.contains(QLatin1String("GetViews")) ? QStringLiteral("failed")
        : validProfileId(profile)                                              ? QStringLiteral("ok")
                                                                               : QStringLiteral("invalid");
    const LibraryViews views = status == QLatin1String("ok") ? m_views.value(profile) : LibraryViews();
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, profile, status, views] {
        --m_pending;
        deliverViews(request, profile, status, views);
    });
}

QString MockLibraryBackend::storeView(const QString &profile, const QString &page, const LibraryView &view)
{
    if (!validProfileId(profile) || !validView(page, view))
        return QStringLiteral("invalid");
    if (m_views.value(profile).value(page) != view) {
        m_views[profile].set(page, view);
        emit viewsChanged(profile);
    }
    return QStringLiteral("ok");
}

void MockLibraryBackend::setView(const QString &profile, const QString &page, const LibraryView &view)
{
    ++m_viewSetCalls;
    ++m_pending;
    QTimer::singleShot(m_viewSetDelayMs, this, [this, profile, page, view] {
        --m_pending;
        const bool fails = m_failingViews.contains(QLatin1String("SetView"));
        emit viewSet(profile, page, fails ? QStringLiteral("failed") : storeView(profile, page, view));
    });
}

void MockLibraryBackend::rescan(const QString &)
{
    QTimer::singleShot(0, this, [this] { emit rescanFinished(); });
}
