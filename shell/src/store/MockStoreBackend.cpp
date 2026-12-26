#include "MockStoreBackend.h"
#include "MockArt.h"
#include "../library/MockLibraryBackend.h"

#include <QDate>
#include <QDateTime>

#include <algorithm>
#include <utility>

namespace {
const QString Broken = QStringLiteral("org.example.Broken");

AppInfo app(const char *id, const char *name, const char *summary, const char *developer, const char *source,
            const char *controller, const char *age, const QStringList &permissions, qulonglong megabytes)
{
    AppInfo a;
    a.id = QString::fromLatin1(id);
    a.name = QString::fromLatin1(name);
    a.summary = QString::fromLatin1(summary);
    a.description = a.summary + QStringLiteral(" This is mock catalogue text, long enough to wrap on a card.");
    a.developer = QString::fromLatin1(developer);
    a.source = QString::fromLatin1(source);
    a.controller = QString::fromLatin1(controller);
    a.ageRating = QString::fromLatin1(age);
    a.permissions = permissions;
    a.permissionsKnown = true;
    a.installedSize = megabytes * 1024 * 1024;
    a.downloadSize = megabytes * 1024 * 1024 * 2 / 5; // a download is smaller than the installed app
    a.version = QStringLiteral("1.0.0");
    a.releaseDate = 1704067200; // 2024-01-01
    a.license = QStringLiteral("GPL-3.0-or-later");
    a.categories = {QStringLiteral("Game")};
    return a;
}
} // namespace

MockStoreBackend::MockStoreBackend(QObject *parent)
    : StoreBackend(parent)
{
    if (qEnvironmentVariable("RUYA_MOCK_FAST") == QLatin1String("1"))
        m_stepMs = 10;
    m_timer.setInterval(m_stepMs);
    connect(&m_timer, &QTimer::timeout, this, [this] { step(); });
    initState();
}

void MockStoreBackend::initState()
{
    m_apps = {
        app("org.example.Racer", "Turbo Racer", "Arcade racing for up to four players.", "Example Games", "official",
            "full", "7+", {"audio", "gamepad"}, 820),
        app("org.example.Puzzle", "Block Puzzle", "A calm falling-blocks puzzler.", "Example Games", "official", "full",
            "all", {"audio", "gamepad"}, 95),
        app("org.example.Platformer", "Pixel Hopper", "Jump, dash and collect every star.", "Tiny Studio", "official",
            "full", "7+", {"audio", "gamepad"}, 310),
        app("org.example.Chess", "Open Chess", "Chess against the computer or a friend.", "Open Source Collective", "community",
            "partial", "all", {"audio"}, 60),
        app("org.example.Retro", "Retro Station", "Play classic console games from your own files.", "Open Source Collective",
            "community", "partial", "12+", {"audio", "gamepad", "home-files"}, 240),
        app("org.example.Player", "Open Player", "Movies and music from your network.", "Open Source Collective", "community",
            "partial", "all", {"audio", "network", "host-files"}, 180),
        app("org.example.Browser", "Web Browser", "Browse the web with a mouse or keyboard.", "Open Source Collective", "community",
            "none", "12+", {"audio", "network", "home-files"}, 410),
        app("org.example.Editor", "Text Editor", "A plain text editor.", "Open Source Collective", "community", "none", "all",
            {"home-files"}, 45),
        app("org.example.Stream", "Game Streamer", "Stream games from your PC.", "Open Source Collective", "community", "full",
            "12+", {"network", "audio", "gamepad", "all-devices"}, 150),
        app("org.example.Tools", "Dev Tools", "Experimental tools, may break.", "Some Developer", "developer", "none",
            "all", {"host-files", "session-bus", "network"}, 75),
        app("org.example.Beta", "Racer Beta", "Next version of Turbo Racer.", "Example Games", "developer", "full",
            "", {"audio", "gamepad", "network"}, 840),
        app("org.example.Broken", "Broken App", "Always fails to install; for tests.", "Example Games", "official",
            "partial", "all", {"audio"}, 20),
        app("org.example.Future", "Next Gen Studio", "Needs a newer RuyaOS than this mock console has.", "Example Games",
            "official", "none", "all", {"audio"}, 30),
        app("org.example.Mednafen", "Mednafen", "Plays PlayStation and Super Nintendo games from your collection.",
            "Open Source Collective", "community", "none", "all", {"audio", "gamepad"}, 35),
    };
    // The emulator of the Library mock's "playwith" scenario (RUY-1685): its systems, as the service serves them
    // (validated ids of systems.toml), are the ROM systems of that scenario's games. It names no controller support,
    // as an emulator need not: the Store's view by system lists it, the controller-filtered rows do not.
    m_apps[indexOf(QStringLiteral("org.example.Mednafen"))].systems = {QStringLiteral("psx"), QStringLiteral("snes")};
    // The mock console is at API level 0 (like RUYA_API_LEVEL); this app asks for more, so the service
    // would say compatible=false. It has controller support, so the Store rows would list it if they could.
    m_level = 0;
    AppInfo &future = m_apps[indexOf(QStringLiteral("org.example.Future"))];
    future.controller = QStringLiteral("full");
    future.minApiLevel = 1;
    applyLevel();
    // Installed from the start; Open Chess has an update that adds a permission, Text Editor one that adds none.
    for (const char *id : {"org.example.Puzzle", "org.example.Chess", "org.example.Editor"})
        m_apps[indexOf(QString::fromLatin1(id))].installed = true;
    for (AppInfo &a : m_apps)
        a.installedVersion = a.installed ? a.version : QString();
    AppInfo &chess = m_apps[indexOf(QStringLiteral("org.example.Chess"))];
    chess.updateAvailable = true;
    chess.newPermissions = {QStringLiteral("all-devices")};
    m_apps[indexOf(QStringLiteral("org.example.Editor"))].updateAvailable = true; // adds nothing
    // The game page data (RUY-523). Turbo Racer has everything: five screenshots (the third one
    // cannot be loaded, for the viewer's error board), notes, a licence and categories. Open Chess is
    // installed at 1.4.2 and its update brings 1.5.0 with notes. Block Puzzle has no description,
    // screenshots or licence (the empty board).
    AppInfo &racer = m_apps[indexOf(QStringLiteral("org.example.Racer"))];
    racer.version = QStringLiteral("1.4.2");
    racer.releaseDate = 1709251200; // 2024-03-01
    racer.releaseNotes = QStringLiteral("Faster cars and a new track.\n\nFixes:\n\n• Steering on the ice track\n• Menu sounds");
    racer.license = QStringLiteral("MIT");
    racer.categories = {QStringLiteral("Game"), QStringLiteral("AdventureGame"), QStringLiteral("LogicGame")};
    racer.description = QStringLiteral("Race around the world with up to four players.\n\nUnlock cars, tune them and beat the ghost laps.");
    const char *captions[] = {"The start grid", "Night race", "Broken picture", "Photo mode", "Podium"};
    for (int n = 0; n < 5; ++n) {
        const QString url = n == 2 ? QStringLiteral("file:///nonexistent/mock-shot-3.png")
                                    : QStringLiteral("file:///mock/racer-%1.png").arg(n + 1);
        racer.screenshots.append(QVariantMap{{QStringLiteral("image"), url},
                                             {QStringLiteral("thumb"), url},
                                             {QStringLiteral("caption"), QString::fromLatin1(captions[n])}});
    }
    for (const char *id : {"org.example.Player", "org.example.Browser", "org.example.Editor", "org.example.Stream",
                           "org.example.Tools", "org.example.Future", "org.example.Mednafen"})
        m_apps[indexOf(QString::fromLatin1(id))].categories = {QStringLiteral("Utility")}; // apps, no games
    m_apps[indexOf(QStringLiteral("org.example.Editor"))].version = QStringLiteral("1.1.0"); // its update
    chess.version = QStringLiteral("1.5.0");
    chess.releaseDate = 1710460800; // 2024-03-15
    chess.installedVersion = QStringLiteral("1.4.2");
    chess.releaseNotes = QStringLiteral("A stronger computer opponent and a new board theme.");
    AppInfo &puzzle = m_apps[indexOf(QStringLiteral("org.example.Puzzle"))];
    puzzle.description.clear();
    puzzle.license.clear();
    // The console's override (RUY-744): Text Editor's home folder is withdrawn; Block Puzzle and Open Chess
    // have only what cannot be withdrawn (sound, controllers).
    m_withdrawn = {{QStringLiteral("org.example.Editor"), {QStringLiteral("home-files")}}};
}

void MockStoreBackend::applyLevel()
{
    for (AppInfo &a : m_apps)
        a.compatible = a.minApiLevel <= m_level;
}

void MockStoreBackend::setApiLevel(int level)
{
    m_level = level;
    applyLevel();
    emit installedChanged();
    emit catalogChanged();
}

void MockStoreBackend::setMinApiLevel(const QString &id, int level)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_apps[at].minApiLevel = level;
    applyLevel();
    emit installedChanged();
    emit catalogChanged();
}

void MockStoreBackend::setUpdateAvailable(const QString &id, bool available)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_apps[at].updateAvailable = available;
    emit installedChanged();
    emit catalogChanged();
}

void MockStoreBackend::setArtDir(const QString &dir)
{
    for (int i = 0; i < m_apps.size(); ++i) {
        m_apps[i].tile = mockArtPath(dir, i);
        if (!m_apps[i].categories.contains(QStringLiteral("Game")))
            m_apps[i].icon = dir + QStringLiteral("/appicon%1.png").arg(i % 3);
    }
    // Turbo Racer's screenshots show pictures too, except the third (a broken URL on purpose).
    const int racer = indexOf(QStringLiteral("org.example.Racer"));
    if (racer >= 0) {
        QVariantList &shots = m_apps[racer].screenshots;
        for (int n = 0; n < shots.size(); ++n) {
            if (n == 2)
                continue;
            QVariantMap shot = shots.at(n).toMap();
            shot.insert(QStringLiteral("image"), mockArtPath(dir, n));
            shot.insert(QStringLiteral("thumb"), mockArtPath(dir, n));
            shots[n] = shot;
        }
    }
    emit catalogChanged();
}

void MockStoreBackend::addApps(int count)
{
    for (int i = 0; i < count; ++i) {
        const QByteArray id = "org.example.Many" + QByteArray::number(i);
        const QByteArray name = "Sample App " + QByteArray::number(i);
        const char *controller = i % 5 == 0 ? "full" : i % 5 == 1 ? "partial" : "none";
        m_apps.append(app(id.constData(), name.constData(), "A made-up app of a large catalogue.", "Open Source Collective",
                          "community", controller, "all", {"audio"}, 10));
    }
    emit catalogChanged();
}

void MockStoreBackend::installOutside(const QString &id, const QString &name, const QStringList &permissions)
{
    AppInfo a = app("", "", "", "", "developer", "none", "all", permissions, 9);
    a.id = id;
    a.name = name;
    a.installed = true;
    m_apps.append(a);
}

void MockStoreBackend::offer(const QString &id, const QString &name)
{
    AppInfo a = app("", "", "", "", "developer", "none", "all", {}, 9);
    a.id = id;
    a.name = name;
    m_apps.append(a);
    emit catalogChanged();
}

void MockStoreBackend::setAppText(const QString &id, const QString &name, const QString &summary,
                                  const QString &developer, const QStringList &permissions)
{
    const int at = indexOf(id);
    if (at < 0)
        return;
    m_apps[at].name = name;
    m_apps[at].summary = summary;
    m_apps[at].description = summary;
    m_apps[at].developer = developer;
    if (!permissions.isEmpty()) {
        m_apps[at].permissions = permissions;
        if (m_apps[at].updateAvailable)
            m_apps[at].newPermissions = permissions;
    }
    emit installedChanged();
    emit catalogChanged();
}

void MockStoreBackend::reset()
{
    m_timer.stop();
    m_paused = false;
    m_jobs.clear();
    m_pausedJobs.clear();
    m_stats.clear();
    jobBook().forgetAll();
    m_finishedJobs.clear();
    m_dataDeleted.clear();
    m_refused.clear();
    m_searchReplyMs = 0;
    m_catalogueFails = false;
    m_permissionsAdmin = true;
    m_permissionsReadable = true;
    m_permissionsDelayMs = 0;
    m_permissionReads = 0;
    m_withdrawnCountsDelayMs = 0;
    m_withdrawnCountReads = 0;
    initState();
    emit installedChanged();
}

int MockStoreBackend::indexOf(const QString &id) const
{
    for (int i = 0; i < m_apps.size(); ++i) {
        if (m_apps.at(i).id == id)
            return i;
    }
    return -1;
}

QList<AppInfo> MockStoreBackend::installedApps() const
{
    QList<AppInfo> out;
    for (const AppInfo &a : m_apps) {
        if (a.installed)
            out.append(listed(a));
    }
    return out;
}

// The lists carry no newPermissions, screenshots or releaseNotes (the service reads those in GetApp only).
AppInfo MockStoreBackend::listed(AppInfo a) const
{
    a = served(std::move(a));
    a.newPermissions.clear();
    a.screenshots.clear();
    a.releaseNotes.clear();
    return a;
}

// An installed app without an update may do what the version there does; the rest only the remote knows.
AppInfo MockStoreBackend::served(AppInfo a) const
{
    if (!m_permissionsReadable && (!a.installed || a.updateAvailable)) {
        a.permissionsKnown = false;
        a.newPermissions.clear();
        if (!a.installed)
            a.permissions.clear();
    }
    return a;
}

void MockStoreBackend::setPermissionsReadable(bool readable)
{
    const bool again = readable && !m_permissionsReadable;
    m_permissionsReadable = readable;
    if (again)
        emit catalogChanged();
}

void MockStoreBackend::setPermissions(const QString &id, const QStringList &permissions)
{
    const int i = indexOf(id);
    if (i >= 0)
        m_apps[i].permissions = permissions;
}

bool MockStoreBackend::approves(const QString &adminId, const QString &adminPin) const
{
    return m_permissionsAdmin || (!adminId.isEmpty() && !adminPin.isEmpty());
}

// Whether an install or the update of `a` brings a high-risk permission that is not `approved`.
static bool asksForMore(const AppInfo &a, const QStringList &approved)
{
    static const QStringList highRisk = {QStringLiteral("all-devices"), QStringLiteral("host-files"),
                                         QStringLiteral("session-bus")}; // Store1.xml, "Approval"
    const QStringList &added = a.installed ? a.newPermissions : a.permissions;
    return std::any_of(added.begin(), added.end(),
                       [&approved](const QString &p) { return highRisk.contains(p) && !approved.contains(p); });
}

QString MockStoreBackend::needsAdmin(const AppInfo &a) const
{
    if (!m_permissionsReadable)
        return QStringLiteral("permissions-unknown");
    return asksForMore(a, {}) ? QStringLiteral("forbidden") : QString();
}

void MockStoreBackend::getApp(const QString &id)
{
    const int i = indexOf(id);
    QTimer::singleShot(0, this, [this, id, i] {
        if (i < 0) {
            emit appLoadFailed(id);
            return;
        }
        AppInfo a = served(m_apps.at(i));
        // As the service: an update's permissions are the app's permissions on its page.
        for (const QString &p : std::as_const(a.newPermissions)) {
            if (!a.permissions.contains(p))
                a.permissions.append(p);
        }
        emit appLoaded(a);
    });
}

namespace {
// What the service withdraws (overrides.rs): the rest stays whatever an admin does.
bool withdrawable(const QString &key)
{
    static const QStringList keys = {QStringLiteral("network"), QStringLiteral("home-files"),
                                     QStringLiteral("host-files"), QStringLiteral("all-devices")};
    return keys.contains(key);
}

// The mock's sandbox floor (RUY-1504): the service computes it from an app's metadata, where the global
// override always takes the session bus; the mock's apps ask for keys only, so this is what the floor takes
// from any of them that asks.
bool consoleWithdrawn(const QString &key)
{
    return key == QLatin1String("session-bus");
}
} // namespace

void MockStoreBackend::getPermissions(const QString &id)
{
    // Read now, delivered later (a slow service answers with what it read then), through the same guard as
    // the D-Bus client's replies.
    ++m_permissionReads;
    const quint64 request = beginPermissionsRequest(id);
    const int i = indexOf(id);
    QString status = QStringLiteral("ok");
    QStringList effective;
    QStringList withdrawn;
    QStringList withdrawable;
    QStringList console;
    if (i < 0 || !m_apps.at(i).installed) {
        status = QStringLiteral("unknown-app");
    } else {
        withdrawn = withdrawnKeys(m_apps.at(i));
        for (const QString &key : m_apps.at(i).permissions) {
            if (consoleWithdrawn(key))
                console.append(key);
            else if (!withdrawn.contains(key))
                effective.append(key);
            if (::withdrawable(key))
                withdrawable.append(key);
        }
        // The controllers stay when all devices are withdrawn (--device=input).
        if (withdrawn.contains(QStringLiteral("all-devices")) && !effective.contains(QStringLiteral("gamepad")))
            effective.append(QStringLiteral("gamepad"));
    }
    const int delay = m_permissionsDelayMs;
    m_permissionsDelayMs = 0;
    ++m_pendingPermissions;
    QTimer::singleShot(delay, this, [=] {
        --m_pendingPermissions;
        deliverPermissions(id, request, status, effective, withdrawn, withdrawable, console);
    });
}

QStringList MockStoreBackend::withdrawnKeys(const AppInfo &app) const
{
    const QStringList taken = m_withdrawn.value(app.id);
    QStringList out;
    for (const QString &key : app.permissions) {
        if (taken.contains(key))
            out.append(key);
    }
    return out;
}

void MockStoreBackend::getWithdrawnCounts()
{
    // Read now, delivered later, through the same guard as the D-Bus client's reply.
    ++m_withdrawnCountReads;
    const quint64 request = beginWithdrawnCountsRequest();
    QVariantMap counts;
    for (const AppInfo &a : std::as_const(m_apps)) {
        const int withdrawn = a.installed ? int(withdrawnKeys(a).size()) : 0;
        if (withdrawn > 0)
            counts.insert(a.id, withdrawn);
    }
    const int delay = m_withdrawnCountsDelayMs;
    m_withdrawnCountsDelayMs = 0;
    ++m_pendingWithdrawnCounts;
    QTimer::singleShot(delay, this, [=] {
        --m_pendingWithdrawnCounts;
        deliverWithdrawnCounts(request, counts);
    });
}

void MockStoreBackend::withdrawPermission(const QString &id, const QString &key)
{
    changePermission(id, key, true);
}

void MockStoreBackend::restorePermission(const QString &id, const QString &key)
{
    changePermission(id, key, false);
}

void MockStoreBackend::changePermission(const QString &id, const QString &key, bool withdraw)
{
    QTimer::singleShot(0, this, [this, id, key, withdraw] {
        const int i = indexOf(id);
        QString status = QStringLiteral("ok");
        if (!m_permissionsAdmin)
            status = QStringLiteral("forbidden");
        else if (i < 0 || !m_apps.at(i).installed)
            status = QStringLiteral("unknown-app");
        else if (!m_apps.at(i).permissions.contains(key))
            status = QStringLiteral("invalid"); // an override never grants
        else if (consoleWithdrawn(key))
            status = QStringLiteral("console-withdrawn");
        else if (!::withdrawable(key))
            status = QStringLiteral("not-withdrawable");
        else if (!withdraw)
            m_withdrawn[id].removeAll(key);
        else if (!m_withdrawn.value(id).contains(key))
            m_withdrawn[id].append(key);
        emit permissionChanged(id, key, status);
    });
}

void MockStoreBackend::resetPermissions(const QString &id)
{
    QTimer::singleShot(0, this, [this, id] {
        const int i = indexOf(id);
        QString status = QStringLiteral("ok");
        if (!m_permissionsAdmin)
            status = QStringLiteral("forbidden");
        else if (i < 0 || !m_apps.at(i).installed)
            status = QStringLiteral("unknown-app");
        else
            m_withdrawn.remove(id);
        emit permissionChanged(id, QString(), status);
    });
}

void MockStoreBackend::refresh()
{
    refreshAfter(0);
}

void MockStoreBackend::refreshDelayed(int ms)
{
    refreshAfter(ms);
}

void MockStoreBackend::refreshAfter(int ms)
{
    const quint64 request = beginInstalledRequest();
    const QList<AppInfo> list = installedApps();
    ++m_pendingReplies;
    QTimer::singleShot(ms, this, [this, request, list] {
        --m_pendingReplies;
        deliverInstalled(request, list);
    });
}

void MockStoreBackend::search(const QString &query, bool gamepadOnly, uint limit)
{
    searchAfter(query, gamepadOnly, limit, m_searchReplyMs);
}

void MockStoreBackend::searchDelayed(int ms)
{
    searchAfter(QString(), false, 0, ms);
}

void MockStoreBackend::searchAfter(const QString &query, bool gamepadOnly, uint limit, int ms)
{
    ++m_searchCount;
    const quint64 request = beginSearchRequest(query, gamepadOnly);
    QList<AppInfo> out;
    for (const AppInfo &a : std::as_const(m_apps)) {
        if (limit != 0 && uint(out.size()) >= limit)
            break;
        if (gamepadOnly && a.controller != QLatin1String("full") && a.controller != QLatin1String("partial"))
            continue;
        if (query.isEmpty() || a.name.contains(query, Qt::CaseInsensitive)
            || a.summary.contains(query, Qt::CaseInsensitive) || a.id.contains(query, Qt::CaseInsensitive))
            out.append(listed(a));
    }
    ++m_pendingReplies;
    QTimer::singleShot(ms, this, [this, query, gamepadOnly, request, out] {
        --m_pendingReplies;
        if (m_catalogueFails && query.isEmpty() && !gamepadOnly)
            failSearch(query, gamepadOnly, request);
        else
            deliverSearch(query, gamepadOnly, request, out);
    });
}

void MockStoreBackend::reject(const QString &id, const QString &status)
{
    QTimer::singleShot(0, this, [this, id, status] { emit jobFinished(id, status); });
}

void MockStoreBackend::startJob(const QString &id, Job::Kind kind, const QStringList &approved)
{
    const auto busy = [&id](const Job &j) { return j.id == id; };
    if (std::any_of(m_jobs.cbegin(), m_jobs.cend(), busy) || std::any_of(m_pausedJobs.cbegin(), m_pausedJobs.cend(), busy)) {
        reject(id, QStringLiteral("busy"));
        return;
    }
    Job job;
    job.id = id;
    job.kind = kind;
    job.approved = approved;
    job.jobId = QStringLiteral("mock-%1").arg(++m_jobCounter);
    const int i = indexOf(id);
    job.title = i >= 0 ? m_apps.at(i).name : id;
    // An install or an update downloads the app's size; a remove fetches nothing.
    job.total = kind == Job::Uninstall || i < 0 ? 0 : m_apps.at(i).downloadSize;
    m_jobs.append(job);
    jobBook().track(job.jobId, id); // as the D-Bus client does once the call is answered
    // The mock's first job is the running one (jobTable); the others are queued at their index.
    const uint at = uint(m_jobs.size() - 1);
    jobBook().onChanged(recordOf(job, at == 0 ? QStringLiteral("running") : QStringLiteral("queued"), at));
    if (!m_paused && !m_timer.isActive())
        m_timer.start();
}

QString MockStoreBackend::phaseOf(const Job &job)
{
    if (job.kind == Job::Update)
        return QStringLiteral("update");
    if (job.kind == Job::Uninstall)
        return QStringLiteral("remove");
    return job.percent < 50 ? QStringLiteral("download") : QStringLiteral("install");
}

StoreJob MockStoreBackend::recordOf(const Job &job, const QString &state, uint position) const
{
    StoreJob r;
    r.id = job.jobId;
    r.appId = job.id;
    r.kind = kindName(job.kind);
    r.state = state;
    r.percent = uint(job.percent);
    r.phase = phaseOf(job);
    r.title = job.title;
    r.source = QStringLiteral("store");
    r.bytesDone = job.bytes;
    r.bytesTotal = job.total;
    r.position = state == QLatin1String("queued") ? position : 0;
    r.resumable = job.kind != Job::Uninstall;
    r.started = job.started;
    if (state == QLatin1String("running") && job.bytes < job.total) {
        // The download is cut into ten steps (0-49 %): a tenth of the total per step.
        r.rateBps = job.total / 10 * 1000 / qulonglong(m_stepMs);
        r.etaS = uint((job.total - job.bytes + r.rateBps - 1) / r.rateBps);
    }
    return r;
}

void MockStoreBackend::announceQueue()
{
    for (int i = 1; i < m_jobs.size(); ++i)
        jobBook().onChanged(recordOf(m_jobs.at(i), QStringLiteral("queued"), uint(i)));
}

void MockStoreBackend::pauseJobs(bool paused)
{
    m_paused = paused;
    if (paused)
        m_timer.stop();
    else if (!m_jobs.isEmpty())
        m_timer.start();
}

// Store1's `play-managed` (RUY-1244): the service refuses every mutation of an app of the console's own `.play` remote, an
// installed one (by its origin) and a removed one the remote still offers. The mock has no remotes: an app named play.<x>
// is one of them.
static bool playManaged(const QString &id)
{
    return id.startsWith(QLatin1String("play."));
}

void MockStoreBackend::install(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen)
{
    const bool approved = approves(adminId, adminPin);
    const int i = indexOf(id);
    if (i < 0)
        reject(id, QStringLiteral("unknown-app"));
    else if (playManaged(id))
        reject(id, QStringLiteral("play-managed"));
    else if (m_apps.at(i).installed)
        reject(id, QStringLiteral("already-installed"));
    else if (!m_apps.at(i).compatible)
        reject(id, QStringLiteral("incompatible"));
    else if (const QString why = approved ? QString() : needsAdmin(m_apps.at(i)); !why.isEmpty())
        reject(id, why);
    else
        startJob(id, Job::Install, approved ? seen : QStringList());
}

void MockStoreBackend::uninstall(const QString &id, bool deleteData)
{
    const int i = indexOf(id);
    if (i < 0) {
        reject(id, QStringLiteral("unknown-app"));
    } else if (playManaged(id)) {
        reject(id, QStringLiteral("play-managed"));
    } else if (!m_apps.at(i).installed) {
        reject(id, QStringLiteral("not-installed"));
    } else {
        if (deleteData)
            m_dataDeleted.insert(id);
        else
            m_dataDeleted.remove(id);
        startJob(id, Job::Uninstall);
    }
}

void MockStoreBackend::update(const QString &id, const QString &adminId, const QString &adminPin, const QStringList &seen)
{
    const bool approved = approves(adminId, adminPin);
    const int i = indexOf(id);
    if (i < 0)
        reject(id, QStringLiteral("unknown-app"));
    else if (playManaged(id))
        reject(id, QStringLiteral("play-managed"));
    else if (!m_apps.at(i).installed)
        reject(id, QStringLiteral("not-installed"));
    else if (!m_apps.at(i).updateAvailable)
        reject(id, QStringLiteral("no-update"));
    else if (!m_apps.at(i).compatible)
        reject(id, QStringLiteral("incompatible"));
    else if (const QString why = approved ? QString() : needsAdmin(m_apps.at(i)); !why.isEmpty())
        reject(id, why);
    else
        startJob(id, Job::Update, approved ? seen : QStringList());
}

void MockStoreBackend::step()
{
    if (m_jobs.isEmpty()) {
        m_timer.stop();
        return;
    }
    Job &job = m_jobs.first();
    if (job.started == 0)
        job.started = QDateTime::currentSecsSinceEpoch();
    job.percent = std::min(100, job.percent + (job.kind == Job::Uninstall ? 50 : 5));
    job.bytes = std::max(job.bytes, job.total * qulonglong(std::min(job.percent, 50)) / 50);
    jobBook().onChanged(recordOf(job, QStringLiteral("running"), 0));

    if (job.kind != Job::Uninstall && m_refused.contains(job.id)) {
        // Before the first byte, as the service's check of the resolved transaction.
        Job done = m_jobs.takeFirst();
        done.bytes = 0;
        AppInfo &a = m_apps[indexOf(done.id)];
        a.updateAvailable = false;
        a.newPermissions.clear();
        finish(done, QStringLiteral("refused"), m_refused.value(done.id), done.kind == Job::Update);
        announceQueue();
    } else if (job.kind != Job::Uninstall && asksForMore(m_apps.at(indexOf(job.id)), job.approved)) {
        // The version Flatpak would deploy, before the first byte too.
        Job done = m_jobs.takeFirst();
        done.bytes = 0;
        finish(done, QStringLiteral("forbidden"));
        announceQueue();
    } else if (job.id == Broken && job.kind == Job::Install && job.percent >= 60) {
        const Job done = m_jobs.takeFirst();
        finish(done, QStringLiteral("failed"));
        announceQueue();
    } else if (job.percent >= 100) {
        const Job done = m_jobs.takeFirst();
        AppInfo &a = m_apps[indexOf(done.id)];
        a.installed = done.kind != Job::Uninstall;
        a.installedVersion = a.installed ? a.version : QString();
        if (done.kind == Job::Update) {
            for (const QString &p : std::as_const(a.newPermissions)) {
                if (!a.permissions.contains(p))
                    a.permissions.append(p);
            }
        }
        a.newPermissions.clear();
        a.updateAvailable = false;
        if (done.kind == Job::Uninstall) {
            MockLibraryBackend::flatpakUninstalled(done.id);
            m_withdrawn.remove(done.id); // as the service: the override goes with the app
        }
        finish(done, QStringLiteral("ok"), QString(), true);
        announceQueue();
    }
    if (m_jobs.isEmpty())
        m_timer.stop();
}

void MockStoreBackend::finish(const Job &job, const QString &status, const QString &reason, bool installedChanged)
{
    StoreJob r = recordOf(job, QStringLiteral("finished"), 0);
    r.status = status;
    r.reason = reason;
    r.rateBps = 0;
    r.etaS = 0;
    if (status == QLatin1String("ok"))
        r.percent = 100;
    r.finished = QDateTime::currentSecsSinceEpoch();
    m_finishedJobs.append(r);
    DayStat &day = m_stats[QDate::currentDate().toString(Qt::ISODate)];
    day.bytes += job.bytes;
    ++day.jobs;
    if (status != QLatin1String("ok") && status != QLatin1String("cancelled"))
        ++day.failed;
    // As the service: the job's last record, then InstalledChanged, then JobFinished.
    jobBook().onChanged(r);
    if (const auto answer = std::exchange(m_answerAsAJobEnds, nullptr))
        answer();
    if (installedChanged)
        emit this->installedChanged();
    jobBook().onFinished(job.jobId, status);
}

QString MockStoreBackend::kindName(Job::Kind kind)
{
    return kind == Job::Install ? QStringLiteral("install")
         : kind == Job::Update  ? QStringLiteral("update")
                                : QStringLiteral("remove");
}

QList<StoreJob> MockStoreBackend::jobTable() const
{
    QList<StoreJob> out = m_finishedJobs;
    for (int i = 0; i < m_jobs.size(); ++i)
        out.append(recordOf(m_jobs.at(i), i == 0 ? QStringLiteral("running") : QStringLiteral("queued"), uint(i)));
    for (const Job &j : std::as_const(m_pausedJobs))
        out.append(recordOf(j, QStringLiteral("paused"), 0));
    return out;
}

void MockStoreBackend::replyJobAction(const QString &action, const QString &job, const QString &status)
{
    QTimer::singleShot(0, this, [this, action, job, status] { emit jobActionDone(action, job, status); });
}

int MockStoreBackend::jobIndex(const QList<Job> &jobs, const QString &jobId)
{
    for (int i = 0; i < jobs.size(); ++i) {
        if (jobs.at(i).jobId == jobId)
            return i;
    }
    return -1;
}

bool MockStoreBackend::finishedJob(const QString &jobId) const
{
    return std::any_of(m_finishedJobs.cbegin(), m_finishedJobs.cend(), [&jobId](const StoreJob &j) { return j.id == jobId; });
}

void MockStoreBackend::pauseJob(const QString &jobId)
{
    const int i = jobIndex(m_jobs, jobId);
    QString status = QStringLiteral("ok");
    if (i < 0) {
        status = jobIndex(m_pausedJobs, jobId) >= 0 || finishedJob(jobId) ? QStringLiteral("wrong-state")
                                                                            : QStringLiteral("unknown-job");
    } else if (m_jobs.at(i).kind == Job::Uninstall) {
        status = QStringLiteral("unsupported");
    } else {
        // Running or queued: it stops and keeps what it fetched; the queue goes on.
        const Job job = m_jobs.takeAt(i);
        m_pausedJobs.append(job);
        jobBook().onChanged(recordOf(job, QStringLiteral("paused"), 0));
        announceQueue();
        if (m_jobs.isEmpty())
            m_timer.stop();
    }
    replyJobAction(QStringLiteral("pause"), jobId, status);
}

void MockStoreBackend::resumeJob(const QString &jobId)
{
    const int i = jobIndex(m_pausedJobs, jobId);
    QString status = QStringLiteral("ok");
    if (i < 0) {
        status = jobIndex(m_jobs, jobId) >= 0 || finishedJob(jobId) ? QStringLiteral("wrong-state")
                                                                      : QStringLiteral("unknown-job");
    } else {
        // Queued first: right after the running job.
        m_jobs.insert(std::min<int>(1, int(m_jobs.size())), m_pausedJobs.takeAt(i));
        if (m_jobs.size() == 1)
            jobBook().onChanged(recordOf(m_jobs.first(), QStringLiteral("queued"), 1));
        announceQueue();
        if (!m_paused && !m_timer.isActive())
            m_timer.start();
    }
    replyJobAction(QStringLiteral("resume"), jobId, status);
}

void MockStoreBackend::cancelJob(const QString &jobId)
{
    QString status = QStringLiteral("ok");
    int i = jobIndex(m_jobs, jobId);
    if (i >= 0) {
        finish(m_jobs.takeAt(i), QStringLiteral("cancelled"));
        announceQueue();
        if (m_jobs.isEmpty())
            m_timer.stop();
    } else if ((i = jobIndex(m_pausedJobs, jobId)) >= 0) {
        finish(m_pausedJobs.takeAt(i), QStringLiteral("cancelled"));
    } else {
        status = finishedJob(jobId) ? QStringLiteral("wrong-state") : QStringLiteral("unknown-job");
    }
    replyJobAction(QStringLiteral("cancel"), jobId, status);
}

void MockStoreBackend::moveJob(const QString &jobId, uint position)
{
    const int i = jobIndex(m_jobs, jobId);
    QString status = QStringLiteral("ok");
    if (i < 0) {
        status = jobIndex(m_pausedJobs, jobId) >= 0 || finishedJob(jobId) ? QStringLiteral("wrong-state")
                                                                            : QStringLiteral("unknown-job");
    } else if (i == 0) {
        status = QStringLiteral("wrong-state"); // it runs
    } else if (position == 0 || position >= uint(m_jobs.size())) {
        status = QStringLiteral("invalid"); // the queued ones are m_jobs[1..]
    } else {
        m_jobs.move(i, int(position));
        announceQueue();
    }
    replyJobAction(QStringLiteral("move"), jobId, status);
}

void MockStoreBackend::getDownloadStats(uint days)
{
    QVariantList out;
    QString status = QStringLiteral("ok");
    if (days < 1 || days > 90) {
        status = QStringLiteral("invalid");
    } else {
        // As the service (ruya_jobs::ledger): newest first, at most `days`, the 90 kept days only.
        const QDate today = QDate::currentDate();
        for (auto it = m_stats.cend(); it != m_stats.cbegin() && out.size() < qsizetype(days);) {
            --it;
            const QDate day = QDate::fromString(it.key(), Qt::ISODate);
            if (it.value().bytes == 0 || day > today || day.daysTo(today) >= 90)
                continue;
            out.append(QVariantMap{{QStringLiteral("day"), it.key()},
                                   {QStringLiteral("bytes"), it.value().bytes},
                                   {QStringLiteral("jobs"), it.value().jobs},
                                   {QStringLiteral("failed"), it.value().failed}});
        }
    }
    QTimer::singleShot(0, this, [this, status, out] { emit downloadStatsLoaded(status, out); });
}

void MockStoreBackend::listJobs()
{
    const quint64 request = jobBook().listSent();
    const QList<StoreJob> table = jobTable();
    QTimer::singleShot(0, this, [this, request, table] { jobBook().listAnswered(request, table); });
}

void MockStoreBackend::listJobsDelayed(int ms)
{
    const quint64 request = jobBook().listSent();
    const QList<StoreJob> table = jobTable();
    ++m_pendingJobLists;
    QTimer::singleShot(ms, this, [this, request, table] {
        --m_pendingJobLists;
        jobBook().listAnswered(request, table);
    });
}

void MockStoreBackend::listJobsAsAJobEnds()
{
    const quint64 request = jobBook().listSent();
    m_answerAsAJobEnds = [this, request, table = jobTable()] { jobBook().listAnswered(request, table); };
}

void MockStoreBackend::listJobsFailing()
{
    const quint64 request = jobBook().listSent();
    ++m_pendingJobLists;
    QTimer::singleShot(0, this, [this, request] {
        --m_pendingJobLists;
        jobBook().listFailed(request);
    });
}

void MockStoreBackend::loseService()
{
    for (const Job &j : std::as_const(m_jobs)) {
        // The service cannot resume Flatpak's transaction: the job ends as failed, interrupted.
        StoreJob r = recordOf(j, QStringLiteral("finished"), 0);
        r.status = QStringLiteral("failed");
        r.reason = QStringLiteral("interrupted");
        r.rateBps = 0;
        r.etaS = 0;
        m_finishedJobs.append(r);
    }
    // Paused jobs are in the service's table on disk: the next owner lists them paused again.
    m_timer.stop();
    m_jobs.clear();
    emit serviceLost(jobBook().lose());
}

void MockStoreBackend::forgetJobs()
{
    endJobsUnheard(QStringLiteral("failed"));
    jobBook().forgetAll();
}

void MockStoreBackend::endJobsUnheard(const QString &status)
{
    for (const Job &j : std::as_const(m_jobs)) {
        StoreJob r = recordOf(j, QStringLiteral("finished"), 0);
        r.status = status;
        r.rateBps = 0;
        r.etaS = 0;
        if (status == QLatin1String("ok"))
            r.percent = 100;
        m_finishedJobs.append(r);
    }
    m_timer.stop();
    m_jobs.clear();
}

void MockStoreBackend::recordFinishedJob(const QString &appId, const QString &kind, const QString &status, bool heard)
{
    StoreJob r;
    r.id = QStringLiteral("mock-other-%1").arg(++m_jobCounter);
    r.appId = appId;
    r.kind = kind;
    r.state = QStringLiteral("finished");
    r.status = status;
    r.source = QStringLiteral("store");
    m_finishedJobs.append(r);
    if (heard) {
        jobBook().onChanged(r);
        jobBook().onFinished(r.id, status);
    }
}

void MockStoreBackend::answerLate(const QString &appId, int records, const QString &status)
{
    StoreJob r;
    r.id = QStringLiteral("mock-late-%1").arg(++m_jobCounter);
    r.appId = appId;
    r.kind = QStringLiteral("install");
    r.state = QStringLiteral("running");
    r.source = QStringLiteral("store");
    jobBook().callSent();
    for (int i = 1; i <= records; ++i) {
        r.percent = uint(i);
        jobBook().onChanged(r);
    }
    if (!status.isEmpty())
        jobBook().onFinished(r.id, status);
    jobBook().callAnswered(r.id, appId);
}

void MockStoreBackend::regainService(const QStringList &finishedApps)
{
    for (StoreJob &j : m_finishedJobs) {
        const bool install = j.kind == QLatin1String("install");
        if (j.reason != QLatin1String("interrupted") || !finishedApps.contains(j.appId)
            || (!install && j.kind != QLatin1String("remove")))
            continue;
        // Flatpak completed it after all: what the service sees now is the result.
        j.status = QStringLiteral("ok");
        j.reason.clear();
        j.percent = 100;
        const int i = indexOf(j.appId);
        if (i >= 0) {
            m_apps[i].installed = install;
            m_apps[i].updateAvailable = false;
        }
    }
    refresh();
    search(QString(), false, 0);
    listJobs();
}
