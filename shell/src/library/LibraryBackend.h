#pragma once

#include "RequestSequence.h"

#include <QList>
#include <QMap>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantMap>

#include <algorithm>

// The launcher's runner resolution of a .play app for one choice (Library1: the item record's runner
// keys, which resolve the package default, and ResolveRunner's "Resolution record"; RUY-903, RUY-905).
// Everything "" (and no fallback) for a native game.
struct LibraryResolution
{
    QString runner;       // "<family> <version>" the launch would use, e.g. "proton-ge GE-Proton11-13"
    QString runnerSource; // "bundled" | "system" (with runner)
    QString runnerTested; // the version the developer tested with; "" when none
    QString resolveError; // one English sentence: why the launch would refuse; "" when it can start
    QString resolveCode;  // its stable code (resolve.*, launch.* or a format code), with resolveError
    bool fallback = false; // the choice cannot be honoured: runner is the package default's

    // As QML sees it: playRunner, playRunnerSource, playRunnerTested, playResolveError, playResolveCode,
    // playFallback.
    void insertInto(QVariantMap &out) const
    {
        out.insert(QStringLiteral("playRunner"), runner);
        out.insert(QStringLiteral("playRunnerSource"), runnerSource);
        out.insert(QStringLiteral("playRunnerTested"), runnerTested);
        out.insert(QStringLiteral("playResolveError"), resolveError);
        out.insert(QStringLiteral("playResolveCode"), resolveCode);
        out.insert(QStringLiteral("playFallback"), fallback);
    }
    QVariantMap toVariant() const
    {
        QVariantMap out;
        insertInto(out);
        return out;
    }
    // The other way (the mock's test hook).
    static LibraryResolution fromVariant(const QVariantMap &v)
    {
        LibraryResolution r;
        r.runner = v.value(QStringLiteral("playRunner")).toString();
        r.runnerSource = v.value(QStringLiteral("playRunnerSource")).toString();
        r.runnerTested = v.value(QStringLiteral("playRunnerTested")).toString();
        r.resolveError = v.value(QStringLiteral("playResolveError")).toString();
        r.resolveCode = v.value(QStringLiteral("playResolveCode")).toString();
        r.fallback = v.value(QStringLiteral("playFallback")).toBool();
        return r;
    }
};

// One installation of a game (Library1 "Installation record", RUY-137): what one source installed.
struct LibraryInstallation
{
    QString id;      // its item id ("steam:<appid>", "flatpak:<id>", "rom:<entry-id>"), the id the runner calls take
    QString source;  // "steam" | "flatpak" | "rom"
    QString launch;
    bool play = false;     // a .play app
    QString runner;        // a .play app's "<family> <version>"; "" when none
    QString version;       // its display version; "" when unknown
    bool available = true; // it can start now
    bool preferred = false; // Play uses it
    QString location;      // a ROM's place: "internal" or a GameData1 location's id, there or not; "" when not said

    QVariantMap toVariant() const
    {
        return {
            {QStringLiteral("id"), id},
            {QStringLiteral("source"), source},
            {QStringLiteral("launch"), launch},
            {QStringLiteral("play"), play},
            {QStringLiteral("runner"), runner},
            {QStringLiteral("version"), version},
            {QStringLiteral("available"), available},
            {QStringLiteral("preferred"), preferred},
            {QStringLiteral("location"), location},
        };
    }
};

// An a{ss} of the contract as QML reads it.
inline QVariantMap stringMapToVariant(const QMap<QString, QString> &map)
{
    QVariantMap out;
    for (auto it = map.constBegin(); it != map.constEnd(); ++it)
        out.insert(it.key(), it.value());
    return out;
}

// One item record of org.ruyaos.Library1 (api/dbus/org.ruyaos.Library1.xml, "Item record"): one game,
// with the keys of its preferred installation (RUY-137).
struct LibraryItem
{
    QString id;
    QString kind = QStringLiteral("game"); // "game" | "app"
    QString title;
    QString source;                        // "steam" | "flatpak" | "rom"
    QString launch;                        // "" for a ROM (no Play yet, RUY-453)
    QMap<QString, QString> art;            // role ("tile", "hero", "icon") -> path or URL
    qlonglong lastPlayed = 0;              // unix seconds, 0 if unknown
    qlonglong added = 0;                   // unix seconds the library first saw it, 0 if unknown (RUY-1880)

    // The console asks which controller the app Play starts sees (Library1 `controller_choice`, RUY-2303).
    bool controllerChoice = false;
    // Then: it is a Windows game or a launcher of them (Library1 `windows`).
    bool windows = false;
    // Then: it is an emulator or a launcher, whose choice counts for every game it runs (Library1 `runs_games`).
    bool runsGames = false;

    // A .play app (RUY-852). The art map then also holds "logo", "card", "cover", "preview",
    // "trailer" and "poster" (the trailer's still) when the package has them.
    bool play = false;
    QStringList genres;
    int playersMin = 0;                    // 0, 0: unknown
    int playersMax = 0;
    QString controller;                    // "full" | "partial" | "none" | ""
    QMap<QString, QString> ageRating;      // OARS attribute -> none | mild | moderate | intense
    QString playTier;                      // "official" | "developer" | "unverified" | "" (unknown)
    QString playSigner;
    QString playSignerKeyId;               // trust.json's signer_id (32 hex); "" when unsigned
    QStringList playScreenshots;           // 1080p screenshot paths in order; empty when none
    // The launcher's own runner resolution for the package's default choice (RUY-903).
    LibraryResolution resolution;
    // A port that needs the player's own copy of a game (play.json requires.rom, RUY-1985; Library1
    // "play_rom_*"): its system, the system's display name, the game's name, the preferred dump's size
    // (0: the package names none), the ROM items it can use, in the launcher's pick order (empty: the
    // player has no copy yet), and by such an item's id the label the package gives that dump ("Europe,
    // Rev 1"; a dump without one is not there). A label is package text for the port's own page only.
    bool requiresRom = false;
    QString playRomSystem;
    QString playRomSystemName;
    QString playRomName;
    qint64 playRomSize = 0;
    QStringList playRomMatches;
    bool playRomMatchesKnown = true; // false: the service has not read the collection yet, QML has neither key below
    QMap<QString, QString> playRomMatchLabels;

    // A ROM entry of the console's collection (RUY-144, Library1 "extra keys of a ROM"): one item per
    // entry, a multi-disc set included.
    QString romSystem;                     // systems.toml id ("psx")
    QString romSystemName;                 // its display name ("PlayStation")
    QString romRegion;                     // "" when unknown
    int romMembers = 0;                    // its files
    int romDiscs = 0;                      // its discs, at least 1 for a ROM
    qint64 romSize = 0;                    // the bytes of all its members
    QStringList romPorts;                  // the .play ports whose requires.rom names it (RUY-1985)

    // RUY-137: the game's installations in the contract's fixed order (one preferred), how sure the
    // grouping is ("single" | "id" | "confirmed") and the ids of the other games with the same title.
    QList<LibraryInstallation> installations;
    QString confidence = QStringLiteral("single");
    QStringList suggestions;

    // Whether any installation is a Steam game (a game the shell hides while Library1 serves another
    // profile's view, ADR-045).
    bool hasSteam() const
    {
        if (installations.isEmpty())
            return source == QLatin1String("steam");
        return std::any_of(installations.cbegin(), installations.cend(),
                           [](const LibraryInstallation &i) { return i.source == QLatin1String("steam"); });
    }
    // The installation Play uses ("" with none listed).
    QString preferredInstallation() const
    {
        for (const LibraryInstallation &i : installations) {
            if (i.preferred)
                return i.id;
        }
        return QString();
    }

    // The record as QML sees it (camelCase keys).
    QVariantMap toVariant() const
    {
        QVariantMap out = {
            {QStringLiteral("id"), id},
            {QStringLiteral("kind"), kind},
            {QStringLiteral("title"), title},
            {QStringLiteral("source"), source},
            {QStringLiteral("launch"), launch},
            {QStringLiteral("art"), stringMapToVariant(art)},
            {QStringLiteral("lastPlayed"), lastPlayed},
            {QStringLiteral("added"), added},
            {QStringLiteral("confidence"), confidence},
            {QStringLiteral("suggestions"), suggestions},
        };
        QVariantList installs;
        for (const LibraryInstallation &i : installations)
            installs.append(i.toVariant());
        out.insert(QStringLiteral("installations"), installs);
        if (controllerChoice)
            out.insert(QStringLiteral("controllerChoice"), true);
        if (windows)
            out.insert(QStringLiteral("windows"), true);
        if (runsGames)
            out.insert(QStringLiteral("runsGames"), true);
        if (play) { // the keys of a .play app exist only for one; every other record is unchanged
            out.insert(QStringLiteral("play"), true);
            out.insert(QStringLiteral("genres"), genres);
            out.insert(QStringLiteral("playersMin"), playersMin);
            out.insert(QStringLiteral("playersMax"), playersMax);
            out.insert(QStringLiteral("controller"), controller);
            out.insert(QStringLiteral("ageRating"), stringMapToVariant(ageRating));
            out.insert(QStringLiteral("playTier"), playTier);
            out.insert(QStringLiteral("playSigner"), playSigner);
            out.insert(QStringLiteral("playSignerKeyId"), playSignerKeyId);
            out.insert(QStringLiteral("playScreenshots"), playScreenshots);
            resolution.insertInto(out);
            if (requiresRom) { // the keys of a port that needs a ROM exist only for one
                out.insert(QStringLiteral("playRomSystem"), playRomSystem);
                out.insert(QStringLiteral("playRomSystemName"), playRomSystemName);
                out.insert(QStringLiteral("playRomName"), playRomName);
                out.insert(QStringLiteral("playRomSize"), playRomSize);
                if (playRomMatchesKnown) {
                    out.insert(QStringLiteral("playRomMatches"), playRomMatches);
                    out.insert(QStringLiteral("playRomMatchLabels"), stringMapToVariant(playRomMatchLabels));
                }
            }
        }
        if (source == QLatin1String("rom")) { // the keys of a ROM exist only for one
            out.insert(QStringLiteral("romSystem"), romSystem);
            out.insert(QStringLiteral("romSystemName"), romSystemName);
            out.insert(QStringLiteral("romRegion"), romRegion);
            out.insert(QStringLiteral("romMembers"), romMembers);
            out.insert(QStringLiteral("romDiscs"), romDiscs);
            out.insert(QStringLiteral("romSize"), romSize);
            out.insert(QStringLiteral("romPorts"), romPorts);
        }
        return out;
    }
};

// One runner of the image (Library1 "Runner record", ListRunners, RUY-959).
struct LibraryRunner
{
    QString family;  // "proton-ge", "wine"
    QString kind;    // "wine" | "proton" | "emulator" | "engine"
    QString version; // "GE-Proton11-13"
    QString licence; // SPDX; "" when runner.json names none
    QString sourceUrl;

    QVariantMap toVariant() const
    {
        return {
            {QStringLiteral("family"), family},
            {QStringLiteral("kind"), kind},
            {QStringLiteral("version"), version},
            {QStringLiteral("licence"), licence},
            {QStringLiteral("sourceUrl"), sourceUrl},
        };
    }
};

// One app that can play a ROM game (Library1 "Candidate record", PlayWithCandidates, RUY-1413).
struct LibraryCandidate
{
    // The kind of a .play port made for the ROM (RUY-2095): a candidate for that game only, never for its system.
    static constexpr QLatin1StringView Port{"port"};

    QString app;            // its Flatpak id
    QString name;           // its title in the library
    QString kind = QStringLiteral("emulator");
    bool chosen = false;    // Play of the game uses it now
    bool isDefault = false; // the system's default (Library1 "default")
    // Where the default comes from ("system_all", "system" or "only"; Library1 "origin", ADR-048 A17.2): "" except
    // on the default's candidate.
    QString origin;

    QVariantMap toVariant() const
    {
        QVariantMap v = {
            {QStringLiteral("app"), app},
            {QStringLiteral("name"), name},
            {QStringLiteral("kind"), kind},
            {QStringLiteral("chosen"), chosen},
            {QStringLiteral("isDefault"), isDefault},
        };
        // As on the wire, the key is there only on the default's record.
        if (!origin.isEmpty())
            v.insert(QStringLiteral("origin"), origin);
        return v;
    }
};

// Library1 PlayWith's answer for one profile and ROM item (RUY-1413): app and origin "" unless status is "ok".
// The mock Session asks the mock Library for it as ruya-session asks Library1 (RUY-1683).
struct PlayWithAnswer
{
    QString status;
    QString app;
    QString origin;
};

// One row of Home (Library1 "Home record", RUY-1879): "continue", "pinned", "added" or "app:<flatpak id>".
struct LibraryHomeRow
{
    QString id;
    bool hidden = false;

    bool operator==(const LibraryHomeRow &o) const { return id == o.id && hidden == o.hidden; }
};

// A profile's Home (Library1 GetHome): every row in order, the pinned games' ids in order and the ids of the
// games hidden from Home.
struct LibraryHome
{
    QList<LibraryHomeRow> rows;
    QStringList pinned;
    QStringList hidden;

    bool operator==(const LibraryHome &o) const { return rows == o.rows && pinned == o.pinned && hidden == o.hidden; }

    // The Home of a profile that changed nothing.
    static LibraryHome defaults()
    {
        LibraryHome h;
        h.rows = {{QStringLiteral("continue")}, {QStringLiteral("pinned")}, {QStringLiteral("added")}};
        return h;
    }
};

// How a profile left one page of the library (Library1 "View record", RUY-1914). The default is what a page that was never
// changed shows. The keys are the same in QML and on the wire.
struct LibraryView
{
    QStringList source;
    QStringList system;
    QString query;
    QString sort = QStringLiteral("played");
    QString size = QStringLiteral("medium");

    bool operator==(const LibraryView &o) const
    {
        return source == o.source && system == o.system && query == o.query && sort == o.sort && size == o.size;
    }
    bool operator!=(const LibraryView &o) const { return !(*this == o); }

    QVariantMap toVariant() const
    {
        return {
            {QStringLiteral("source"), source},
            {QStringLiteral("system"), system},
            {QStringLiteral("query"), query},
            {QStringLiteral("sort"), sort},
            {QStringLiteral("size"), size},
        };
    }
    // A key that is not there has its default.
    static LibraryView fromVariant(const QVariantMap &v)
    {
        LibraryView view;
        view.source = v.value(QStringLiteral("source")).toStringList();
        view.system = v.value(QStringLiteral("system")).toStringList();
        view.query = v.value(QStringLiteral("query")).toString();
        view.sort = v.value(QStringLiteral("sort"), view.sort).toString();
        view.size = v.value(QStringLiteral("size"), view.size).toString();
        return view;
    }
};

// A profile's views by page ("games", "apps"): a page whose view is the default one is absent.
class LibraryViews
{
public:
    LibraryView value(const QString &page) const { return m_views.value(page); }
    void set(const QString &page, const LibraryView &view)
    {
        if (view == LibraryView())
            m_views.remove(page);
        else
            m_views.insert(page, view);
    }
    bool operator==(const LibraryViews &o) const { return m_views == o.m_views; }

    QVariantMap toVariant() const
    {
        QVariantMap out;
        for (auto it = m_views.cbegin(); it != m_views.cend(); ++it)
            out.insert(it.key(), it->toVariant());
        return out;
    }

private:
    QMap<QString, LibraryView> m_views;
};

// Transport behind the Library QML singleton: org.ruyaos.Library1 over D-Bus, or a mock.
// Results arrive asynchronously through signals.
class LibraryBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // The library as profile sees it ("" is nobody: the console's items); answers with itemsListed.
    virtual void listItems(const QString &profile) = 0;
    // Everything is read again, profile's Steam games too; answers with rescanFinished.
    virtual void rescan(const QString &profile) = 0;
    // RUY-959. listRunners answers with runnersListed; the choice calls with their own signals.
    // `status` is a Library1 status string ("ok", "unknown", "not_play", "invalid", "failed").
    virtual void listRunners() = 0;
    // RUY-1877: the installed apps (Library1 InstalledApps); answers with imageAppsListed (those of the image's own
    // installation) and installedAppsListed (all of them, RUY-2455), and an answer that failed says nothing. The
    // backend asks again by itself when Library1 says they may have changed.
    virtual void listImageApps() = 0;
    virtual void getRunnerChoice(const QString &profile, const QString &id) = 0;
    virtual void setRunnerChoice(const QString &profile, const QString &id, const QString &choice) = 0;
    virtual void resolveRunner(const QString &id, const QString &choice) = 0;
    // RUY-2340: which controller the app sees ("auto", "match" or "xbox" for the profile). getControllerChoice answers with
    // controllerChoiceAnswered and the same `ask`, setControllerChoice with controllerChoiceSet. status as above, and
    // "no_choice".
    virtual void getControllerChoice(int ask, const QString &profile, const QString &id) = 0;
    virtual void setControllerChoice(const QString &profile, const QString &id, const QString &choice) = 0;
    // RUY-137: the profile's say over its games. Each answers with installationCallFinished (call is the
    // Library1 method name, status a Library1 status string); ItemsChanged follows a change of the list.
    virtual void setPreferredInstallation(const QString &profile, const QString &game, const QString &installation) = 0;
    virtual void linkInstallations(const QString &profile, const QString &a, const QString &b) = 0;
    virtual void unlinkInstallation(const QString &profile, const QString &installation) = 0;
    // RUY-1413, Play with (ADR-048 A13): which app plays ROM item `item` ("rom:<entry-id>", or "system:<id>" for the
    // system's default, which only the system layers answer: A17.2). playWith answers
    // with playWithAnswered (app and origin "" unless status is "ok"), playWithCandidates with
    // playWithCandidatesListed, setPlayWith (key "system:<id>" or "item:rom:<entry-id>", app "" clears, allProfiles:
    // the console's all-profiles layer) with playWithSet, which carries its `call`. status: a Library1 status string ("ok", "no_app",
    // "unknown", "invalid", "not_allowed", "failed").
    virtual void playWith(const QString &profile, const QString &item) = 0;
    virtual void playWithCandidates(const QString &profile, const QString &item) = 0;
    virtual void setPlayWith(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                             quint64 call) = 0;
    // RUY-2009: which entries of the collection a package that is not installed can use (Library1 MatchRom): its system and
    // its dumps' SHA-1s, as Play1 Inspect names them. Answers with romMatched; the same for every profile.
    virtual void matchRom(const QString &system, const QStringList &sha1s) = 0;
    // RUY-1879, the profile's Home. getHome answers with homeAnswered; each setter with homeCallFinished (call: the
    // Library1 method name, target: its row or item, status: a Library1 status string,
    // hidden: whether the call asked to hide, false for one that hides and shows nothing), and homeChanged follows
    // when the Home changed. An index past the end is the last place.
    virtual void getHome(const QString &profile) = 0;
    virtual void setHomeRowHidden(const QString &profile, const QString &row, bool hidden) = 0;
    virtual void moveHomeRow(const QString &profile, const QString &row, uint index) = 0;
    virtual void pinItem(const QString &profile, const QString &item) = 0;
    virtual void unpinItem(const QString &profile, const QString &item) = 0;
    virtual void movePin(const QString &profile, const QString &item, uint index) = 0;
    virtual void setItemHidden(const QString &profile, const QString &item, bool hidden) = 0;
    // RUY-1914, the profile's library views. getViews answers with viewsAnswered; setView (all of the page's view) with
    // viewSet, after viewsChanged when the views changed.
    virtual void getViews(const QString &profile) = 0;
    virtual void setView(const QString &profile, const QString &page, const LibraryView &view) = 0;

signals:
    // The list of `profile`. status: "ok"; "reading" (ADR-065: the items known so far, a first read has not ended, and
    // itemsChanged follows when it has); "invalid", with no items; "failed" when there was no answer, with none either.
    void itemsListed(const QString &profile, const QString &status, const QList<LibraryItem> &items);
    // Some profile's list changed in the service or a first read ended, or a service that appeared has its own: the facade lists again, and reads the
    // Home again, which depends on the list.
    void itemsChanged();
    void rescanFinished();
    void runnersListed(const QList<LibraryRunner> &runners);
    void imageAppsListed(const QStringList &appIds);
    void installedAppsListed(const QStringList &appIds);
    void runnerChoiceAnswered(const QString &profile, const QString &id, const QString &status, const QString &choice);
    void runnerChoiceSet(const QString &profile, const QString &id, const QString &choice, const QString &status);
    // resolution: all "" unless status is "ok".
    void runnerResolved(const QString &id, const QString &choice, const QString &status, const LibraryResolution &resolution);
    // Library1 RunnerChoiceChanged.
    void runnerChoiceChanged(const QString &profile, const QString &id, const QString &choice);
    // choice, pads ("match" or "xbox", what the next launch gives) and why ("player", "package" or "kind") are "" unless
    // status is "ok".
    void controllerChoiceAnswered(const QString &profile, const QString &id, const QString &status, const QString &choice,
                                  const QString &pads, const QString &why, int ask);
    void controllerChoiceSet(const QString &profile, const QString &id, const QString &choice, const QString &status);
    // Library1 ControllerChoiceChanged.
    void controllerChoiceChanged(const QString &profile, const QString &id, const QString &choice);
    void installationCallFinished(const QString &profile, const QString &call, const QString &status);
    void playWithAnswered(const QString &profile, const QString &item, const QString &status, const QString &app,
                          const QString &origin);
    void playWithCandidatesListed(const QString &profile, const QString &item, const QString &status,
                                  const QList<LibraryCandidate> &candidates);
    // entries: ROM item ids in the launcher's pick order, empty unless status is "ok" ("failed": it cannot be told now).
    void romMatched(const QString &system, const QStringList &sha1s, const QString &status, const QStringList &entries);
    void playWithSet(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                     const QString &status, quint64 call);
    // home: empty unless status is "ok".
    void homeAnswered(const QString &profile, const QString &status, const LibraryHome &home);
    void homeCallFinished(const QString &profile, const QString &call, const QString &target, const QString &status,
                          bool hidden);
    // Library1 HomeChanged.
    void homeChanged(const QString &profile);
    // views: empty unless status is "ok". status here and in viewSet: a Library1 status string.
    void viewsAnswered(const QString &profile, const QString &status, const LibraryViews &views);
    void viewSet(const QString &profile, const QString &page, const QString &status);
    // Library1 ViewsChanged.
    void viewsChanged(const QString &profile);

protected:
    // Replies can arrive out of order: number each ListItems request when it is sent and report a
    // reply only if no newer one was reported already (RequestSequence.h, T-181, T-191).
    quint64 beginListRequest() { return m_listSeq.begin(); }
    // A failure is an outcome too: an older reply after it is stale.
    void deliverList(quint64 request, const QString &profile, const QString &status, const QList<LibraryItem> &items)
    {
        if (m_listSeq.accept(request))
            emit itemsListed(profile, status, items);
    }
    // ListRunners replies, the same way.
    quint64 beginRunnersRequest() { return m_runnersSeq.begin(); }
    bool acceptRunners(quint64 request) { return m_runnersSeq.accept(request); }
    void deliverRunners(quint64 request, const QList<LibraryRunner> &runners)
    {
        if (acceptRunners(request))
            emit runnersListed(runners);
    }
    // InstalledApps replies, the same way.
    quint64 beginImageAppsRequest() { return m_imageAppsSeq.begin(); }
    // `all`: every installed app; `image`: those of the image's installation.
    void deliverInstalledApps(quint64 request, const QStringList &all, const QStringList &image)
    {
        if (!m_imageAppsSeq.accept(request))
            return;
        emit imageAppsListed(image);
        emit installedAppsListed(all);
    }
    // GetHome replies, the same way; a failure is reported too (and an older reply after it is stale).
    quint64 beginHomeRequest() { return m_homeSeq.begin(); }
    void deliverHome(quint64 request, const QString &profile, const QString &status, const LibraryHome &home)
    {
        if (m_homeSeq.accept(request))
            emit homeAnswered(profile, status, home);
    }
    // GetViews replies: only the newest request's counts. A change of the views asks again, so an answer to an older request
    // may be from before it.
    quint64 beginViewsRequest() { return m_viewsSeq.begin(); }
    void deliverViews(quint64 request, const QString &profile, const QString &status, const LibraryViews &views)
    {
        if (m_viewsSeq.acceptLatest(request))
            emit viewsAnswered(profile, status, views);
    }
    // MatchRom replies, the same way as the others: the newest question is the one that counts (one package page asks at a time).
    quint64 beginMatchRequest() { return m_matchSeq.begin(); }
    void deliverMatch(quint64 request, const QString &system, const QStringList &sha1s, const QString &status,
                      const QStringList &entries)
    {
        if (m_matchSeq.accept(request))
            emit romMatched(system, sha1s, status, entries);
    }

private:
    RequestSequence m_listSeq;
    RequestSequence m_runnersSeq;
    RequestSequence m_imageAppsSeq;
    RequestSequence m_homeSeq;
    RequestSequence m_viewsSeq;
    RequestSequence m_matchSeq;
};
