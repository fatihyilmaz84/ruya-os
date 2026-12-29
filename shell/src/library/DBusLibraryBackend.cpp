#include "DBusLibraryBackend.h"

#include "LibraryItemRecord.h"

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusVariant>

#include <utility>

namespace {
const QString Service = QStringLiteral("org.ruyaos.Library1");
const QString Path = QStringLiteral("/org/ruyaos/Library1");
const QString Interface = QStringLiteral("org.ruyaos.Library1");

QDBusConnection chooseBus()
{
    return qEnvironmentVariable("RUYA_DBUS") == QLatin1String("session") ? QDBusConnection::sessionBus()
                                                                          : QDBusConnection::systemBus();
}

// a{ss}
QMap<QString, QString> parseArt(const QDBusArgument &arg)
{
    QMap<QString, QString> out;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString key;
        QString value;
        arg.beginMapEntry();
        arg >> key >> value;
        arg.endMapEntry();
        out.insert(key, value);
    }
    arg.endMap();
    return out;
}

// a{sv}
QVariantMap parseDict(const QDBusArgument &arg)
{
    QVariantMap out;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString key;
        QDBusVariant value;
        arg.beginMapEntry();
        arg >> key >> value;
        arg.endMapEntry();
        out.insert(key, value.variant());
    }
    arg.endMap();
    return out;
}

// The Resolution record (and the runner keys of an item record).
LibraryResolution toResolution(const QVariantMap &d)
{
    LibraryResolution r;
    r.runner = d.value(QStringLiteral("play_runner")).toString();
    r.runnerSource = d.value(QStringLiteral("play_runner_source")).toString();
    r.runnerTested = d.value(QStringLiteral("play_runner_tested")).toString();
    r.resolveError = d.value(QStringLiteral("play_resolve_error")).toString();
    r.resolveCode = d.value(QStringLiteral("play_resolve_code")).toString();
    r.fallback = d.value(QStringLiteral("play_fallback")).toBool();
    return r;
}

LibraryRunner toRunner(const QVariantMap &d)
{
    LibraryRunner r;
    r.family = d.value(QStringLiteral("family")).toString();
    r.kind = d.value(QStringLiteral("kind")).toString();
    r.version = d.value(QStringLiteral("version")).toString();
    r.licence = d.value(QStringLiteral("licence")).toString();
    r.sourceUrl = d.value(QStringLiteral("source_url")).toString();
    return r;
}

// aa{sv}, each record through convert.
template <typename T, typename Convert>
QList<T> records(const QVariant &v, Convert convert)
{
    QList<T> out;
    const QDBusArgument arg = v.value<QDBusArgument>();
    arg.beginArray();
    while (!arg.atEnd())
        out.append(convert(parseDict(arg)));
    arg.endArray();
    return out;
}

// The Home record.
LibraryHome toHome(const QVariantMap &d)
{
    LibraryHome h;
    const QVariant rows = d.value(QStringLiteral("rows"));
    if (rows.canConvert<QDBusArgument>()) { // a(sb)
        const QDBusArgument arg = rows.value<QDBusArgument>();
        arg.beginArray();
        while (!arg.atEnd()) {
            LibraryHomeRow row;
            arg.beginStructure();
            arg >> row.id >> row.hidden;
            arg.endStructure();
            h.rows.append(row);
        }
        arg.endArray();
    }
    h.pinned = d.value(QStringLiteral("pinned")).toStringList();
    h.hidden = d.value(QStringLiteral("hidden")).toStringList();
    return h;
}

// a{sa{sv}}: the View record of each page.
LibraryViews toViews(const QDBusArgument &arg)
{
    LibraryViews views;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString page;
        arg.beginMapEntry();
        arg >> page;
        const QVariantMap view = parseDict(arg);
        arg.endMapEntry();
        views.set(page, LibraryView::fromVariant(view));
    }
    arg.endMap();
    return views;
}

LibraryCandidate toCandidate(const QVariantMap &d)
{
    LibraryCandidate c;
    c.app = d.value(QStringLiteral("app")).toString();
    c.name = d.value(QStringLiteral("name")).toString();
    c.kind = d.value(QStringLiteral("kind"), c.kind).toString();
    c.chosen = d.value(QStringLiteral("chosen")).toBool();
    c.isDefault = d.value(QStringLiteral("default")).toBool();
    c.origin = d.value(QStringLiteral("origin")).toString();
    return c;
}


LibraryItem toItem(const QVariantMap &d)
{
    LibraryItem i;
    i.id = d.value(QStringLiteral("id")).toString();
    i.kind = d.value(QStringLiteral("kind"), i.kind).toString();
    i.title = d.value(QStringLiteral("title")).toString();
    i.source = d.value(QStringLiteral("source")).toString();
    i.launch = d.value(QStringLiteral("launch")).toString();
    const QVariant art = d.value(QStringLiteral("art"));
    if (art.canConvert<QDBusArgument>())
        i.art = parseArt(art.value<QDBusArgument>());
    i.lastPlayed = d.value(QStringLiteral("last_played")).toLongLong();
    i.added = d.value(QStringLiteral("added")).toLongLong();
    i.controllerChoice = d.value(QStringLiteral("controller_choice")).toBool();
    i.windows = d.value(QStringLiteral("windows")).toBool();
    i.runsGames = d.value(QStringLiteral("runs_games")).toBool();
    i.play = d.value(QStringLiteral("play")).toBool();
    if (i.play) {
        i.genres = d.value(QStringLiteral("genres")).toStringList();
        const QVariant players = d.value(QStringLiteral("players"));
        if (players.canConvert<QDBusArgument>()) { // (uu)
            const QDBusArgument arg = players.value<QDBusArgument>();
            uint lo = 0;
            uint hi = 0;
            arg.beginStructure();
            arg >> lo >> hi;
            arg.endStructure();
            i.playersMin = int(lo);
            i.playersMax = int(hi);
        }
        i.controller = d.value(QStringLiteral("controller")).toString();
        const QVariant rating = d.value(QStringLiteral("age_rating"));
        if (rating.canConvert<QDBusArgument>())
            i.ageRating = parseArt(rating.value<QDBusArgument>()); // a{ss} as well
        i.playTier = d.value(QStringLiteral("play_tier")).toString();
        i.playSigner = d.value(QStringLiteral("play_signer")).toString();
        i.playSignerKeyId = d.value(QStringLiteral("play_signer_key_id")).toString();
        i.playScreenshots = d.value(QStringLiteral("play_screenshots")).toStringList();
        i.resolution = toResolution(d);
        i.requiresRom = d.contains(QStringLiteral("play_rom_system")); // RUY-1985: a port that needs a ROM
        if (i.requiresRom) {
            i.playRomSystem = d.value(QStringLiteral("play_rom_system")).toString();
            i.playRomSystemName = d.value(QStringLiteral("play_rom_system_name")).toString();
            i.playRomName = d.value(QStringLiteral("play_rom_name")).toString();
            i.playRomSize = d.value(QStringLiteral("play_rom_size")).toLongLong();
            i.playRomMatchesKnown = d.contains(QStringLiteral("play_rom_matches"));
            i.playRomMatches = d.value(QStringLiteral("play_rom_matches")).toStringList();
            const QVariant labels = d.value(QStringLiteral("play_rom_match_labels"));
            if (labels.canConvert<QDBusArgument>())
                i.playRomMatchLabels = parseArt(labels.value<QDBusArgument>()); // a{ss} as well
        }
    }
    if (i.source == QLatin1String("rom")) { // RUY-144: a ROM entry's keys
        i.romSystem = d.value(QStringLiteral("rom_system")).toString();
        i.romSystemName = d.value(QStringLiteral("rom_system_name")).toString();
        i.romRegion = d.value(QStringLiteral("rom_region")).toString();
        i.romMembers = d.value(QStringLiteral("rom_members")).toInt();
        i.romDiscs = d.value(QStringLiteral("rom_discs")).toInt();
        i.romSize = d.value(QStringLiteral("rom_size")).toLongLong();
        i.romPorts = d.value(QStringLiteral("rom_ports")).toStringList();
    }
    const QVariant installs = d.value(QStringLiteral("installations"));
    if (installs.canConvert<QDBusArgument>())
        i.installations = records<LibraryInstallation>(installs, libraryInstallationFromRecord);
    i.confidence = d.value(QStringLiteral("confidence"), i.confidence).toString();
    i.suggestions = d.value(QStringLiteral("suggestions")).toStringList();
    return i;
}
} // namespace

LibraryInstallation libraryInstallationFromRecord(const QVariantMap &d)
{
    LibraryInstallation i;
    i.id = d.value(QStringLiteral("id")).toString();
    i.source = d.value(QStringLiteral("source")).toString();
    i.launch = d.value(QStringLiteral("launch")).toString();
    i.play = d.value(QStringLiteral("play")).toBool();
    i.runner = d.value(QStringLiteral("runner")).toString();
    i.version = d.value(QStringLiteral("version")).toString();
    i.available = d.value(QStringLiteral("available"), true).toBool();
    i.preferred = d.value(QStringLiteral("preferred")).toBool();
    i.location = d.value(QStringLiteral("location")).toString();
    return i;
}

LibraryItem libraryItemFromRecord(const QVariantMap &d)
{
    return toItem(d);
}

DBusLibraryBackend::DBusLibraryBackend(QObject *parent)
    : LibraryBackend(parent)
    , m_bus(chooseBus())
    , m_watcher(Service, m_bus, QDBusServiceWatcher::WatchForRegistration, this)
{
    connect(&m_watcher, &QDBusServiceWatcher::serviceRegistered, this, [this] {
        emit itemsChanged(); // the facade reads the list and the signed-in profile's Home, and views it could not read before
        listRunners();
        listImageApps();
    });
    m_bus.connect(Service, Path, Interface, QStringLiteral("InstalledAppsChanged"), this, SLOT(listImageApps()));
    m_bus.connect(Service, Path, Interface, QStringLiteral("ItemsChanged"), this, SIGNAL(itemsChanged()));
    m_bus.connect(Service, Path, Interface, QStringLiteral("RunnerChoiceChanged"), this,
                  SIGNAL(runnerChoiceChanged(QString, QString, QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("ControllerChoiceChanged"), this,
                  SIGNAL(controllerChoiceChanged(QString, QString, QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("HomeChanged"), this, SIGNAL(homeChanged(QString)));
    m_bus.connect(Service, Path, Interface, QStringLiteral("ViewsChanged"), this, SIGNAL(viewsChanged(QString)));
}

void DBusLibraryBackend::call(const QString &method, const QVariantList &args, int outArgs, Answer done)
{
    auto msg = QDBusMessage::createMethodCall(Service, Path, Interface, method);
    msg.setArguments(args);
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [method, outArgs, done = std::move(done)](QDBusPendingCallWatcher *w) {
                w->deleteLater();
                const QDBusMessage reply = w->reply();
                const bool ok = reply.type() == QDBusMessage::ReplyMessage && reply.arguments().size() >= outArgs;
                if (!ok)
                    qWarning("ruya-shell: Library1 %s failed: %s", qPrintable(method), qPrintable(reply.errorMessage()));
                done(ok, reply.arguments());
            });
}

void DBusLibraryBackend::listItems(const QString &profile)
{
    const quint64 request = beginListRequest();
    call(QStringLiteral("ListItems"), {profile}, 2, [this, request, profile](bool ok, const QVariantList &out) {
        if (ok)
            deliverList(request, profile, out.at(0).toString(), records<LibraryItem>(out.at(1), toItem));
        else
            deliverList(request, profile, QStringLiteral("failed"), {});
    });
}

void DBusLibraryBackend::listRunners()
{
    const quint64 request = beginRunnersRequest();
    call(QStringLiteral("ListRunners"), {}, 1, [this, request](bool ok, const QVariantList &out) {
        if (!ok) {
            acceptRunners(request);
            return;
        }
        deliverRunners(request, records<LibraryRunner>(out.constFirst(), toRunner));
    });
}

void DBusLibraryBackend::listImageApps()
{
    const quint64 request = beginImageAppsRequest();
    call(QStringLiteral("InstalledApps"), {}, 2, [this, request](bool ok, const QVariantList &out) {
        // Not "ok": nothing new is known, and what is known stays.
        if (!ok || out.at(0).toString() != QLatin1String("ok"))
            return;
        QStringList all;
        QStringList image;
        const auto rows = out.at(1).value<QDBusArgument>(); // a(ssss): id, installation, commit, maker
        rows.beginArray();
        while (!rows.atEnd()) {
            QString id, installation, commit, maker;
            rows.beginStructure();
            rows >> id >> installation >> commit >> maker;
            rows.endStructure();
            all.append(id);
            if (installation == QLatin1String("image"))
                image.append(id);
        }
        rows.endArray();
        deliverInstalledApps(request, all, image);
    });
}

void DBusLibraryBackend::getRunnerChoice(const QString &profile, const QString &id)
{
    call(QStringLiteral("GetRunnerChoice"), {profile, id}, 2, [this, profile, id](bool ok, const QVariantList &out) {
        if (ok)
            emit runnerChoiceAnswered(profile, id, out.at(0).toString(), out.at(1).toString());
        else
            emit runnerChoiceAnswered(profile, id, QStringLiteral("failed"), QString());
    });
}

void DBusLibraryBackend::setRunnerChoice(const QString &profile, const QString &id, const QString &choice)
{
    call(QStringLiteral("SetRunnerChoice"), {profile, id, choice}, 1,
         [this, profile, id, choice](bool ok, const QVariantList &out) {
             emit runnerChoiceSet(profile, id, choice, ok ? out.constFirst().toString() : QStringLiteral("failed"));
         });
}

void DBusLibraryBackend::getControllerChoice(int ask, const QString &profile, const QString &id)
{
    call(QStringLiteral("GetControllerChoice"), {profile, id}, 4, [this, ask, profile, id](bool ok, const QVariantList &out) {
        if (ok)
            emit controllerChoiceAnswered(profile, id, out.at(0).toString(), out.at(1).toString(), out.at(2).toString(),
                                          out.at(3).toString(), ask);
        else
            emit controllerChoiceAnswered(profile, id, QStringLiteral("failed"), QString(), QString(), QString(), ask);
    });
}

void DBusLibraryBackend::setControllerChoice(const QString &profile, const QString &id, const QString &choice)
{
    call(QStringLiteral("SetControllerChoice"), {profile, id, choice}, 1,
         [this, profile, id, choice](bool ok, const QVariantList &out) {
             emit controllerChoiceSet(profile, id, choice, ok ? out.constFirst().toString() : QStringLiteral("failed"));
         });
}

void DBusLibraryBackend::resolveRunner(const QString &id, const QString &choice)
{
    call(QStringLiteral("ResolveRunner"), {id, choice}, 2, [this, id, choice](bool ok, const QVariantList &out) {
        if (ok)
            emit runnerResolved(id, choice, out.at(0).toString(),
                                toResolution(parseDict(out.at(1).value<QDBusArgument>())));
        else
            emit runnerResolved(id, choice, QStringLiteral("failed"), LibraryResolution());
    });
}

void DBusLibraryBackend::installationCall(const QString &method, const QString &profile, const QVariantList &args)
{
    call(method, args, 1, [this, profile, method](bool ok, const QVariantList &out) {
        emit installationCallFinished(profile, method, ok ? out.constFirst().toString() : QStringLiteral("failed"));
    });
}

void DBusLibraryBackend::setPreferredInstallation(const QString &profile, const QString &game, const QString &installation)
{
    installationCall(QStringLiteral("SetPreferredInstallation"), profile, {profile, game, installation});
}

void DBusLibraryBackend::linkInstallations(const QString &profile, const QString &a, const QString &b)
{
    installationCall(QStringLiteral("LinkInstallations"), profile, {profile, a, b});
}

void DBusLibraryBackend::unlinkInstallation(const QString &profile, const QString &installation)
{
    installationCall(QStringLiteral("UnlinkInstallation"), profile, {profile, installation});
}

void DBusLibraryBackend::playWith(const QString &profile, const QString &item)
{
    call(QStringLiteral("PlayWith"), {profile, item}, 3, [this, profile, item](bool ok, const QVariantList &out) {
        if (ok)
            emit playWithAnswered(profile, item, out.at(0).toString(), out.at(1).toString(), out.at(2).toString());
        else
            emit playWithAnswered(profile, item, QStringLiteral("failed"), QString(), QString());
    });
}

void DBusLibraryBackend::playWithCandidates(const QString &profile, const QString &item)
{
    call(QStringLiteral("PlayWithCandidates"), {profile, item}, 2, [this, profile, item](bool ok, const QVariantList &out) {
        if (ok)
            emit playWithCandidatesListed(profile, item, out.at(0).toString(),
                                          records<LibraryCandidate>(out.at(1), toCandidate));
        else
            emit playWithCandidatesListed(profile, item, QStringLiteral("failed"), {});
    });
}

void DBusLibraryBackend::matchRom(const QString &system, const QStringList &sha1s)
{
    const quint64 request = beginMatchRequest();
    call(QStringLiteral("MatchRom"), {system, sha1s}, 2, [this, request, system, sha1s](bool ok, const QVariantList &out) {
        if (ok)
            deliverMatch(request, system, sha1s, out.at(0).toString(), out.at(1).toStringList());
        else
            deliverMatch(request, system, sha1s, QStringLiteral("failed"), {});
    });
}

void DBusLibraryBackend::setPlayWith(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                                      quint64 number)
{
    call(QStringLiteral("SetPlayWith"), {profile, key, app, allProfiles}, 1,
         [this, profile, key, app, allProfiles, number](bool ok, const QVariantList &out) {
             emit playWithSet(profile, key, app, allProfiles,
                              ok ? out.constFirst().toString() : QStringLiteral("failed"), number);
         });
}

void DBusLibraryBackend::getHome(const QString &profile)
{
    const quint64 request = beginHomeRequest();
    call(QStringLiteral("GetHome"), {profile}, 2, [this, request, profile](bool ok, const QVariantList &out) {
        const QString status = ok ? out.at(0).toString() : QStringLiteral("failed");
        const bool read = status == QLatin1String("ok");
        deliverHome(request, profile, status,
                    read ? toHome(parseDict(out.at(1).value<QDBusArgument>())) : LibraryHome());
    });
}

void DBusLibraryBackend::homeCall(const QString &method, const QString &profile, const QString &target,
                                  const QVariantList &args, bool hidden)
{
    call(method, args, 1, [this, profile, method, target, hidden](bool ok, const QVariantList &out) {
        emit homeCallFinished(profile, method, target, ok ? out.constFirst().toString() : QStringLiteral("failed"),
                              hidden);
    });
}

void DBusLibraryBackend::setHomeRowHidden(const QString &profile, const QString &row, bool hidden)
{
    homeCall(QStringLiteral("SetHomeRowHidden"), profile, row, {profile, row, hidden}, hidden);
}

void DBusLibraryBackend::moveHomeRow(const QString &profile, const QString &row, uint index)
{
    homeCall(QStringLiteral("MoveHomeRow"), profile, row, {profile, row, index});
}

void DBusLibraryBackend::pinItem(const QString &profile, const QString &item)
{
    homeCall(QStringLiteral("PinItem"), profile, item, {profile, item});
}

void DBusLibraryBackend::unpinItem(const QString &profile, const QString &item)
{
    homeCall(QStringLiteral("UnpinItem"), profile, item, {profile, item});
}

void DBusLibraryBackend::movePin(const QString &profile, const QString &item, uint index)
{
    homeCall(QStringLiteral("MovePin"), profile, item, {profile, item, index});
}

void DBusLibraryBackend::setItemHidden(const QString &profile, const QString &item, bool hidden)
{
    homeCall(QStringLiteral("SetItemHidden"), profile, item, {profile, item, hidden}, hidden);
}

void DBusLibraryBackend::getViews(const QString &profile)
{
    const quint64 request = beginViewsRequest();
    call(QStringLiteral("GetViews"), {profile}, 2, [this, request, profile](bool ok, const QVariantList &out) {
        const QString status = ok ? out.at(0).toString() : QStringLiteral("failed");
        const bool read = status == QLatin1String("ok");
        deliverViews(request, profile, status, read ? toViews(out.at(1).value<QDBusArgument>()) : LibraryViews());
    });
}

void DBusLibraryBackend::setView(const QString &profile, const QString &page, const LibraryView &view)
{
    call(QStringLiteral("SetView"), {profile, page, view.toVariant()}, 1,
         [this, profile, page](bool ok, const QVariantList &out) {
             emit viewSet(profile, page, ok ? out.constFirst().toString() : QStringLiteral("failed"));
         });
}

void DBusLibraryBackend::rescan(const QString &profile)
{
    call(QStringLiteral("Rescan"), {profile}, 0, [this](bool, const QVariantList &) { emit rescanFinished(); });
}
