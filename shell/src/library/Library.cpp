#include "Library.h"
#include "ServicesChoice.h"

#include "DBusLibraryBackend.h"
#include "MockLibraryBackend.h"
#include "Usage.h"

#include <algorithm>
#include <utility>

namespace {
constexpr int RecentCount = 8;
}

Library::Library(std::unique_ptr<LibraryBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    // An answer for a profile that is not in front any more is dropped.
    connect(m_backend.get(), &LibraryBackend::itemsListed, this,
            [this](const QString &profile, const QString &status, const QList<LibraryItem> &items) {
                if (profile != m_profile)
                    return;
                // Never a part of the library with "it is whole": the word changes before the items on "reading", else after.
                const bool whole = status != QLatin1String("reading");
                if (!whole)
                    setItemsLoaded(false);
                if (status != QLatin1String("failed")) {
                    m_listed = items;
                    rebuild(true);
                    if (!m_available) {
                        m_available = true;
                        emit availableChanged();
                    }
                }
                if (whole)
                    setItemsLoaded(true);
            });
    connect(m_backend.get(), &LibraryBackend::itemsChanged, this, [this] {
        m_backend->listItems(m_profile);
        readHome(); // which pins and hidden items are served, and under which ids, follows the list
        if (m_viewsFailed)
            readViews();
    });
    connect(m_backend.get(), &LibraryBackend::rescanFinished, this, &Library::rescanned);
    connect(m_backend.get(), &LibraryBackend::runnersListed, this, [this](const QList<LibraryRunner> &runners) {
        m_runners.clear();
        for (const LibraryRunner &r : runners)
            m_runners.append(r.toVariant());
        emit runnersChanged();
    });
    connect(m_backend.get(), &LibraryBackend::imageAppsListed, this, [this](const QStringList &appIds) {
        m_imageApps = appIds;
        findConsoleApps();
    });
    connect(m_backend.get(), &LibraryBackend::installedAppsListed, this, &Library::installedAppsListed);
    // The choice answers are the signed-in profile's: one asked for (or changed for) a profile that is not
    // in front any more is dropped, as NotificationCentre drops another profile's list.
    connect(m_backend.get(), &LibraryBackend::runnerChoiceAnswered, this,
            [this](const QString &profile, const QString &id, const QString &status, const QString &choice) {
                if (profile == m_profile)
                    emit runnerChoiceAnswered(gameOf(id), status, choice);
            });
    connect(m_backend.get(), &LibraryBackend::runnerChoiceSet, this,
            [this](const QString &profile, const QString &id, const QString &choice, const QString &status) {
                if (profile == m_profile)
                    emit runnerChoiceSet(gameOf(id), choice, status);
            });
    connect(m_backend.get(), &LibraryBackend::runnerChoiceChanged, this,
            [this](const QString &profile, const QString &id, const QString &choice) {
                if (profile == m_profile && !m_profile.isEmpty())
                    emit runnerChoiceChanged(gameOf(id), choice);
            });
    connect(m_backend.get(), &LibraryBackend::controllerChoiceAnswered, this,
            [this](const QString &profile, const QString &id, const QString &status, const QString &choice,
                   const QString &pads, const QString &why, int ask) {
                if (profile == m_profile)
                    emit controllerChoiceAnswered(gameOf(id), status, choice, pads, why, ask);
            });
    connect(m_backend.get(), &LibraryBackend::controllerChoiceSet, this,
            [this](const QString &profile, const QString &id, const QString &choice, const QString &status) {
                if (profile == m_profile)
                    emit controllerChoiceSet(gameOf(id), choice, status);
            });
    connect(m_backend.get(), &LibraryBackend::controllerChoiceChanged, this,
            [this](const QString &profile, const QString &id, const QString &choice) {
                if (profile == m_profile && !m_profile.isEmpty())
                    emit controllerChoiceChanged(gameOf(id), choice);
            });
    connect(m_backend.get(), &LibraryBackend::runnerResolved, this,
            [this](const QString &id, const QString &choice, const QString &status, const LibraryResolution &r) {
                emit runnerResolved(gameOf(id), choice, status, r.toVariant());
            });
    connect(m_backend.get(), &LibraryBackend::installationCallFinished, this,
            [this](const QString &profile, const QString &call, const QString &status) {
                if (profile == m_profile)
                    emit installationCallFinished(call, status);
            });
    connect(m_backend.get(), &LibraryBackend::playWithAnswered, this,
            [this](const QString &profile, const QString &item, const QString &status, const QString &app,
                   const QString &origin) {
                if (profile == m_profile)
                    emit playWithAnswered(item, status, app, origin);
            });
    connect(m_backend.get(), &LibraryBackend::playWithCandidatesListed, this,
            [this](const QString &profile, const QString &item, const QString &status,
                   const QList<LibraryCandidate> &candidates) {
                if (profile != m_profile)
                    return;
                QVariantList list;
                for (const LibraryCandidate &c : candidates)
                    list.append(c.toVariant());
                emit playWithCandidatesListed(item, status, list);
            });
    connect(m_backend.get(), &LibraryBackend::romMatched, this, &Library::romMatched);
    connect(m_backend.get(), &LibraryBackend::playWithSet, this,
            [this](const QString &profile, const QString &key, const QString &app, bool allProfiles,
                   const QString &status, quint64 call) {
                if (profile == m_profile)
                    emit playWithSet(key, app, allProfiles, status, call);
            });
    connect(m_backend.get(), &LibraryBackend::homeAnswered, this,
            [this](const QString &profile, const QString &status, const LibraryHome &home) {
                if (profile != m_profile)
                    return;
                if (status == QLatin1String("ok"))
                    m_waitingHome = home;
                else if (!m_homeLoaded && !m_waitingHome)
                    m_waitingHome = LibraryHome::defaults();
                followUsage();
            });
    connect(m_backend.get(), &LibraryBackend::homeChanged, this, [this](const QString &profile) {
        if (profile == m_profile)
            readHome();
    });
    connect(m_backend.get(), &LibraryBackend::homeCallFinished, this,
            [this](const QString &profile, const QString &call, const QString &target, const QString &status,
                   bool hidden) {
                if (profile == m_profile)
                    emit homeCallFinished(call, target, status, hidden);
            });
    connect(m_backend.get(), &LibraryBackend::viewsAnswered, this,
            [this](const QString &profile, const QString &status, LibraryViews views) {
                if (profile != m_profile)
                    return;
                m_viewsFailed = status != QLatin1String("ok");
                if (m_viewsFailed && m_viewsLoaded)
                    return;
                for (auto write = m_viewWrites.cbegin(); write != m_viewWrites.cend(); ++write) {
                    if (write.key().first == profile)
                        views.set(write.key().second, write->view);
                }
                setViews(views, true);
            });
    connect(m_backend.get(), &LibraryBackend::viewsChanged, this, [this](const QString &profile) {
        if (profile == m_profile)
            readViews();
    });
    connect(m_backend.get(), &LibraryBackend::viewSet, this,
            [this](const QString &profile, const QString &page, const QString &status) {
                const auto write = m_viewWrites.find({profile, page});
                if (write == m_viewWrites.end())
                    return;
                const bool stored = status == QLatin1String("ok");
                if (!stored)
                    qWarning("ruya-shell: the view of %s was not stored: %s", qPrintable(page), qPrintable(status));
                if (write->view != write->sent)
                    sendView(profile, page);
                else if (stored || profile != m_profile)
                    m_viewWrites.erase(write);
                else
                    write->open = false;
            });
    m_backend->listItems(m_profile);
    m_backend->listRunners();
    m_backend->listImageApps();
}

Library::~Library() = default;

Library *Library::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<LibraryBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock)
        backend = std::make_unique<MockLibraryBackend>();
    else
        backend = std::make_unique<DBusLibraryBackend>();
    auto *library = new Library(std::move(backend));
    if (qmlEngine)
        library->setUsage(qmlEngine->singletonInstance<Usage *>("RuyaShell", "Usage"));
    return library;
}

void Library::setUsage(Usage *usage)
{
    m_usage = usage;
    if (!usage)
        return;
    connect(usage, &Usage::lastPlayedChanged, this, &Library::followUsage);
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        usage->mockSetPlayRecord(mock->playRecord());
    followUsage();
}

void Library::followUsage()
{
    rebuild(false);
    if (m_waitingHome && !(m_usage && m_usage->awaitsLastPlayed(m_profile)))
        setHome(*std::exchange(m_waitingHome, std::nullopt), true);
}

void Library::rescan()
{
    m_backend->rescan(m_profile);
}

void Library::setProfile(const QString &profile)
{
    if (profile == m_profile)
        return;
    m_profile = profile;
    // What the last list holds of the profile before leaves at once: its Steam games, and every game of more than one
    // installation (its links made it, or it is drawn and started as the installation that profile prefers).
    m_listed.removeIf([](const LibraryItem &i) { return i.hasSteam() || i.installations.size() > 1; });
    for (LibraryItem &i : m_listed)
        i.suggestions.clear();
    setItemsLoaded(false);      // first: a Home without rows and a library that is whole read as an empty one
    setHome(LibraryHome(), false);
    m_waitingHome.reset();
    m_viewWrites.removeIf([](ViewWrites::iterator write) { return !write->open; });
    m_viewsFailed = false;
    setViews(LibraryViews(), profile.isEmpty());
    emit profileChanged();
    followUsage();
    m_backend->listItems(profile);
    readHome();
    readViews();
}

void Library::setItemsLoaded(bool loaded)
{
    if (loaded == m_itemsLoaded)
        return;
    m_itemsLoaded = loaded;
    emit itemsLoadedChanged();
}

void Library::readHome()
{
    if (!m_profile.isEmpty())
        m_backend->getHome(m_profile);
}

void Library::setHome(const LibraryHome &home, bool loaded)
{
    if (home == m_home && loaded == m_homeLoaded)
        return;
    m_home = home;
    m_homeLoaded = loaded;
    m_homeRows.clear();
    for (const LibraryHomeRow &r : home.rows)
        m_homeRows.append(QVariantMap{{QStringLiteral("id"), r.id}, {QStringLiteral("hidden"), r.hidden}});
    emit homeChanged();
}

void Library::readViews()
{
    if (!m_profile.isEmpty())
        m_backend->getViews(m_profile);
}

void Library::setViews(const LibraryViews &views, bool loaded)
{
    if (views == m_views && loaded == m_viewsLoaded)
        return;
    m_views = views;
    m_viewsLoaded = loaded;
    emit viewsChanged();
}

void Library::setView(const QString &page, const QVariantMap &view)
{
    const LibraryView next = LibraryView::fromVariant(view);
    if (m_profile.isEmpty() || next == m_views.value(page))
        return;
    ViewWrite &write = m_viewWrites[{m_profile, page}];
    write.view = next;
    if (!write.open)
        sendView(m_profile, page);
    LibraryViews views = m_views;
    views.set(page, next);
    setViews(views, m_viewsLoaded);
}

void Library::sendView(const QString &profile, const QString &page)
{
    ViewWrite &write = m_viewWrites[{profile, page}];
    write.sent = write.view;
    write.open = true;
    m_backend->setView(profile, page, write.sent);
}

void Library::setHomeRowHidden(const QString &row, bool hidden)
{
    m_backend->setHomeRowHidden(m_profile, row, hidden);
}

void Library::moveHomeRow(const QString &row, int index)
{
    m_backend->moveHomeRow(m_profile, row, uint(std::max(0, index)));
}

void Library::pinItem(const QString &item)
{
    m_backend->pinItem(m_profile, item);
}

void Library::unpinItem(const QString &item)
{
    m_backend->unpinItem(m_profile, item);
}

void Library::movePin(const QString &item, int index)
{
    m_backend->movePin(m_profile, item, uint(std::max(0, index)));
}

void Library::setItemHidden(const QString &item, bool hidden)
{
    m_backend->setItemHidden(m_profile, item, hidden);
}

void Library::mockHomeDelayed(const QString &profile, int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->getHomeDelayed(profile, ms);
}

void Library::mockHoldList(bool hold)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->holdList(hold);
}

void Library::mockHoldFirstRead(const QString &profile, bool hold)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->holdFirstRead(profile, hold);
}

void Library::mockFailFirstRead(const QString &profile)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->failFirstRead(profile);
}

void Library::mockFailList(bool fail)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setFailingList(fail);
}

void Library::mockHoldHome(bool hold)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->holdHome(hold);
}

void Library::mockFailHomeCalls(const QStringList &calls)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setFailingHomeCalls(calls);
}

void Library::mockSetHomeRows(const QString &profile, const QVariantList &rows)
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    if (!mock)
        return;
    QList<LibraryHomeRow> list;
    for (const QVariant &v : rows) {
        const QVariantMap m = v.toMap();
        list.append({m.value(QStringLiteral("id")).toString(), m.value(QStringLiteral("hidden")).toBool()});
    }
    mock->setHomeRows(profile, list);
}

void Library::mockViewsDelayed(const QString &profile, int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->getViewsDelayed(profile, ms);
}

void Library::mockHoldViews(bool hold)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->holdViews(hold);
}

void Library::mockFailViewCalls(const QStringList &calls)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setFailingViewCalls(calls);
}

void Library::mockViewSetDelayMs(int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setViewSetDelayMs(ms);
}

QString Library::mockStoreView(const QString &profile, const QString &page, const QVariantMap &view)
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    return mock ? mock->storeView(profile, page, LibraryView::fromVariant(view)) : QString();
}

QVariantMap Library::mockStoredViews(const QString &profile) const
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    return mock ? mock->storedViews(profile).toVariant() : QVariantMap();
}

int Library::mockViewSetCalls() const
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    return mock ? mock->viewSetCalls() : 0;
}

void Library::rebuild(bool listed)
{
    QVariantList items;
    QVariantList games;
    QVariantList apps;
    QVariantList recent;
    QList<LibraryItem> ordered = m_listed;
    if (m_usage) {
        for (LibraryItem &i : ordered) {
            for (const LibraryInstallation &installation : std::as_const(i.installations))
                i.lastPlayed = std::max(i.lastPlayed, qlonglong(m_usage->lastPlayed(m_profile, installation.id)));
        }
    }
    // Library1 orders by its own last_played, then by title: what has no time keeps that order.
    std::stable_sort(ordered.begin(), ordered.end(),
                     [](const LibraryItem &a, const LibraryItem &b) { return a.lastPlayed > b.lastPlayed; });
    for (const LibraryItem &i : std::as_const(ordered)) {
        const QVariantMap v = i.toVariant();
        items.append(v);
        if (i.kind == QLatin1String("game"))
            games.append(v);
        else if (i.kind == QLatin1String("app"))
            apps.append(v);
        if (i.lastPlayed > 0 && recent.size() < RecentCount)
            recent.append(v);
    }
    if (!listed && items == m_items)
        return;
    m_items = items;
    m_games = games;
    m_apps = apps;
    m_recent = recent;
    emit itemsChanged();
    findConsoleApps();
}

void Library::findConsoleApps()
{
    QStringList found;
    for (const LibraryItem &i : std::as_const(m_listed)) {
        if (i.kind != QLatin1String("app"))
            continue;
        for (const QString &app : std::as_const(m_imageApps)) {
            if (i.id == QLatin1String("flatpak:") + app)
                found.append(i.id);
        }
    }
    if (found == m_consoleApps)
        return;
    m_consoleApps = found;
    emit consoleAppsChanged();
}

QString Library::installationOf(const QString &game) const
{
    for (const LibraryItem &i : m_listed) {
        if (i.id == game) {
            const QString preferred = i.preferredInstallation();
            return preferred.isEmpty() ? game : preferred;
        }
    }
    return game;
}

QString Library::gameOf(const QString &installation) const
{
    for (const LibraryItem &i : m_listed) {
        for (const LibraryInstallation &inst : i.installations) {
            if (inst.id == installation)
                return inst.preferred ? i.id : installation; // another installation's answer is not the game's
        }
    }
    return installation;
}

void Library::runnerChoice(const QString &id)
{
    m_backend->getRunnerChoice(m_profile, installationOf(id));
}

void Library::setRunnerChoice(const QString &id, const QString &choice)
{
    m_backend->setRunnerChoice(m_profile, installationOf(id), choice);
}

int Library::controllerChoice(const QString &id)
{
    m_backend->getControllerChoice(++m_lastControllerAsk, m_profile, installationOf(id));
    return m_lastControllerAsk;
}

int Library::controllerChoiceOfApp(const QString &appId)
{
    m_backend->getControllerChoice(++m_lastControllerAsk, m_profile, QStringLiteral("flatpak:") + appId);
    return m_lastControllerAsk;
}

void Library::setControllerChoice(const QString &id, const QString &choice)
{
    m_backend->setControllerChoice(m_profile, installationOf(id), choice);
}

void Library::setPreferredInstallation(const QString &game, const QString &installation)
{
    m_backend->setPreferredInstallation(m_profile, game, installation);
}

void Library::linkInstallations(const QString &a, const QString &b)
{
    m_backend->linkInstallations(m_profile, a, b);
}

void Library::unlinkInstallation(const QString &installation)
{
    m_backend->unlinkInstallation(m_profile, installation);
}

void Library::playWith(const QString &item)
{
    m_backend->playWith(m_profile, item);
}

void Library::playWithCandidates(const QString &item)
{
    m_backend->playWithCandidates(m_profile, item);
}

void Library::matchRom(const QString &system, const QStringList &sha1s)
{
    m_backend->matchRom(system, sha1s);
}

quint64 Library::setPlayWith(const QString &key, const QString &app, bool allProfiles)
{
    const quint64 call = ++m_playWithCalls;
    m_backend->setPlayWith(m_profile, key, app, allProfiles, call);
    return call;
}

void Library::mockSetTemporaryGuests(const QStringList &guests)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setTemporaryGuests(guests);
}

void Library::mockSetResolution(const QString &id, const QString &choice, const QVariantMap &resolution)
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    if (!mock)
        return;
    mock->setResolution(id, choice, LibraryResolution::fromVariant(resolution));
}

void Library::mockFailRunnerCalls(const QStringList &calls)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setFailingRunnerCalls(calls);
}

void Library::mockSetControllerPads(const QString &id, const QString &pads)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setControllerPads(id, pads);
}

void Library::mockControllerDelayMs(int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setControllerDelayMs(ms);
}

void Library::mockFailInstallationCalls(const QStringList &calls)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setFailingInstallationCalls(calls);
}

void Library::mockAddEmulator(const QString &appId, const QString &name, const QStringList &systems)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->addEmulator(appId, name, systems);
}

std::optional<PlayWithAnswer> Library::mockPlayWith(const QString &profile, const QString &item) const
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        return mock->playWithAnswer(profile, item);
    return std::nullopt;
}

void Library::resolveRunner(const QString &id, const QString &choice)
{
    m_backend->resolveRunner(installationOf(id), choice);
}

void Library::mockSetImageApps(const QStringList &appIds)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setImageApps(appIds);
}

void Library::mockSetRunners(const QVariantList &runners, int ms)
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    if (!mock)
        return;
    QList<LibraryRunner> list;
    for (const QVariant &v : runners) {
        const QVariantMap m = v.toMap();
        LibraryRunner r;
        r.family = m.value(QStringLiteral("family")).toString();
        r.kind = m.value(QStringLiteral("kind")).toString();
        r.version = m.value(QStringLiteral("version")).toString();
        r.licence = m.value(QStringLiteral("licence")).toString();
        r.sourceUrl = m.value(QStringLiteral("sourceUrl")).toString();
        list.append(r);
    }
    mock->setRunners(list);
    mock->listRunnersDelayed(ms);
}

void Library::launch(const QString &id)
{
    const QVariantMap found = item(id);
    if (found.isEmpty()) {
        qWarning("ruya-shell: Library.launch: unknown item %s", qPrintable(id));
        return;
    }
    emit launchRequested(id, found.value(QStringLiteral("launch")).toString());
}

// The Flatpak application id an item starts ("flatpak:<id>" in its launch spec), or "".
static QString flatpakIdOf(const QVariantMap &item)
{
    const QString prefix = QStringLiteral("flatpak:");
    const QString spec = item.value(QStringLiteral("launch")).toString();
    return spec.startsWith(prefix) ? spec.mid(prefix.size()) : QString();
}

QString Library::sessionAppId(const QString &id) const
{
    return flatpakIdOf(item(id));
}

QStringList Library::sessionAppIds(const QString &id) const
{
    const QVariantMap found = item(id);
    QStringList out;
    const QString preferred = flatpakIdOf(found);
    if (!preferred.isEmpty())
        out.append(preferred);
    for (const QVariant &inst : found.value(QStringLiteral("installations")).toList()) {
        const QString appId = flatpakIdOf(inst.toMap());
        if (!appId.isEmpty() && !out.contains(appId))
            out.append(appId);
    }
    return out;
}

QVariantMap Library::itemForApp(const QString &appId) const
{
    if (appId.isEmpty())
        return {};
    for (const QVariant &v : m_items) {
        const QVariantMap m = v.toMap();
        if (flatpakIdOf(m) == appId)
            return m;
    }
    // An installation Play does not use (it ran before the player chose another one).
    for (const QVariant &v : m_items) {
        const QVariantMap m = v.toMap();
        for (const QVariant &inst : m.value(QStringLiteral("installations")).toList()) {
            if (flatpakIdOf(inst.toMap()) == appId)
                return m;
        }
    }
    return {};
}

QVariantMap Library::item(const QString &id) const
{
    for (const QVariant &v : m_items) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("id")).toString() == id)
            return m;
    }
    return {};
}

void Library::resetMockForTests(const QString &scenario)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get())) {
        mock->reset(scenario);
        if (m_usage)
            m_usage->mockSetPlayRecord(mock->playRecord());
    }
}

void Library::mockPlayWithSetDelayMs(int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setPlayWithSetDelayMs(ms);
}

void Library::mockPlayWithDelayMs(int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setPlayWithDelayMs(ms);
}

void Library::mockListDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->listItemsDelayed(m_profile, ms);
}

void Library::mockRemoveItem(const QString &id)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->removeItem(id);
}

void Library::mockSetRomMatches(const QString &port, const QStringList &matches, const QVariantMap &labels)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setRomMatches(port, matches, labels);
}

void Library::mockSetRomName(const QString &port, const QString &name)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setRomName(port, name);
}

void Library::mockSetRomPlace(const QStringList &roms, const QString &location, bool available)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setRomPlace(roms, location, available);
}

void Library::mockAddRom(const QString &id, const QString &title, const QString &system, const QString &sha1, bool available)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->addRom(id, title, system, sha1, available);
}

void Library::mockSetCollectionRead(bool read)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->setCollectionRead(read);
}

void Library::mockMatchRomDelayed(const QString &system, const QStringList &sha1s, int ms)
{
    if (auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get()))
        mock->matchRomDelayed(system, sha1s, ms);
}

int Library::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockLibraryBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}
