#pragma once

#include "LibraryBackend.h"

#include <QMap>
#include <QObject>
#include <QPair>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>

#include <memory>
#include <optional>

class Usage;

// QML face of org.ruyaos.Library1: everything installed that can be started.
// Backend: RUYA_SERVICES picks it (ServicesChoice.h).
//
// Items are plain objects, one per game (RUY-137): { id, kind, title, source, launch, art, lastPlayed,
// added, installations, confidence, suggestions }. added: unix seconds the library first saw the item, 0
// if unknown (RUY-1880, Home's Recently added). The keys but id, lastPlayed, added and the last three are the game's
// preferred installation's, so launch is what Play starts. installations: [{ id, source, launch, play,
// runner, version, available, preferred, location }] in Library1's fixed order; confidence "single" | "id" |
// "confirmed"; suggestions: the ids of the other games with the same title.
class Library : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // Every item, last played first. `lastPlayed` is the later of Library1's (known for Steam games only) and the signed-in
    // profile's own play record (Usage, RUY-2120), over the item's installations: the one last played time of the shell.
    Q_PROPERTY(QVariantList items READ items NOTIFY itemsChanged)
    // The items with kind "game".
    Q_PROPERTY(QVariantList games READ games NOTIFY itemsChanged)
    // The items with kind "app" (the Apps section; a game is never in it, an app never in `games`).
    Q_PROPERTY(QVariantList apps READ apps NOTIFY itemsChanged)
    // The eight most recently played items (lastPlayed > 0), newest first.
    Q_PROPERTY(QVariantList recent READ recent NOTIFY itemsChanged)
    // True once the service has answered (always, for the mock).
    Q_PROPERTY(bool available READ isAvailable NOTIFY availableChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)
    // The image's runners (Library1 ListRunners, RUY-959), in its order: { family, kind, version,
    // licence, sourceUrl } ("" for an absent licence or source). Read at start and whenever the
    // service appears; the mock lists the pinned GE-Proton and Wine.
    Q_PROPERTY(QVariantList runners READ runners NOTIFY runnersChanged)
    // The console's own apps (RUY-1877: the ROM Manager), by item id ("flatpak:<app id>"): the items of kind "app" whose
    // Flatpak is in the image's own, read-only installation (Library1 InstalledApps). No name or id of an app's choice
    // makes it one. Empty until the service has answered.
    Q_PROPERTY(QStringList consoleApps READ consoleApps NOTIFY consoleAppsChanged)
    // Whose library this is, and whose runner choices the choice calls read and store (Shell binds the signed-in
    // profile, as it does NotificationCentre's; "" = nobody: the console's items, and Library1 refuses the choice calls as
    // "invalid"). A change takes the profile before's Steam games and links out of `items` at once.
    Q_PROPERTY(QString profile READ profile WRITE setProfile NOTIFY profileChanged)
    // The signed-in profile's Home (Library1 GetHome, RUY-1879, 02 section 1.10). homeRows: every row in the player's order,
    // { id, hidden }, id "continue" | "pinned" | "added" | "app:<flatpak id>" (an id the shell does not know may be
    // listed). pinnedIds: the pinned games' ids in order. hiddenItemIds: the ids of the games hidden from Home. The ids are
    // those of `items`, once both were read after a change. All three are empty and homeLoaded false from a profile
    // change until its own answer is here and the order of `items` is known (the profile's play record is in them, or the
    // wait for it is over: Usage.awaitsLastPlayed, RUY-2120), so rows are not shown in an order that then changes. When that
    // first read fails, it is the default Home, so Home is never left without its rows.
    Q_PROPERTY(QVariantList homeRows READ homeRows NOTIFY homeChanged)
    Q_PROPERTY(QStringList pinnedIds READ pinnedIds NOTIFY homeChanged)
    Q_PROPERTY(QStringList hiddenItemIds READ hiddenItemIds NOTIFY homeChanged)
    Q_PROPERTY(bool homeLoaded READ isHomeLoaded NOTIFY homeChanged)
    // How the signed-in profile left the pages of the library (Library1 GetViews, RUY-1914, 02 section 1.11), by page
    // ("games", "apps"): { source, system, query, sort, size }; a page with the default view is absent. A setView counts here
    // at once. Empty and viewsLoaded false from a profile change until its own answer is here, so no page shows a view
    // that then changes. When that read fails, every page has the default view,
    // as nobody's have.
    Q_PROPERTY(QVariantMap views READ views NOTIFY viewsChanged)
    Q_PROPERTY(bool viewsLoaded READ isViewsLoaded NOTIFY viewsChanged)
    // `items` is the whole library of `profile`: false from a profile change until ListItems answered for it, and while that
    // answer is "reading" (ADR-065): then `items` holds what is known so far, and the library is not to be called empty.
    // Library1 ends "reading" by itself. A list that cannot be read counts as read.
    Q_PROPERTY(bool itemsLoaded READ isItemsLoaded NOTIFY itemsLoadedChanged)

public:
    explicit Library(std::unique_ptr<LibraryBackend> backend, QObject *parent = nullptr);
    ~Library() override;

    static Library *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList items() const { return m_items; }
    QVariantList games() const { return m_games; }
    QVariantList apps() const { return m_apps; }
    QVariantList recent() const { return m_recent; }
    bool isAvailable() const { return m_available; }
    bool isMock() const { return m_backend->isMock(); }
    QVariantList runners() const { return m_runners; }
    QStringList consoleApps() const { return m_consoleApps; }
    QString profile() const { return m_profile; }
    QVariantList homeRows() const { return m_homeRows; }
    QStringList pinnedIds() const { return m_home.pinned; }
    QStringList hiddenItemIds() const { return m_home.hidden; }
    bool isHomeLoaded() const { return m_homeLoaded; }
    bool isItemsLoaded() const { return m_itemsLoaded; }
    QVariantMap views() const { return m_views.toVariant(); }
    bool isViewsLoaded() const { return m_viewsLoaded; }
    // Whose play record the items' times come from; without one they are Library1's.
    void setUsage(Usage *usage);
    void setProfile(const QString &profile);

    // The signed-in profile's runner choice for a .play item (Library1, RUY-959, RUY-905): "package",
    // "bundled" or "system". The choice calls follow `profile`, so QML never passes a profile id. Each
    // answers with its signal (status: a Library1 status string); an answer for a profile that is no
    // longer in front is dropped. runnerChoice asks for the stored choice (runnerChoiceAnswered).
    Q_INVOKABLE void runnerChoice(const QString &id);
    Q_INVOKABLE void setRunnerChoice(const QString &id, const QString &choice);
    // What the launch would run the item with for that choice: resolution has playRunner,
    // playRunnerSource, playRunnerTested, playResolveError, playResolveCode ("" when absent) and
    // playFallback, as an item has. Profile-free (Library1 ResolveRunner).
    Q_INVOKABLE void resolveRunner(const QString &id, const QString &choice);
    // RUY-2340: which controller the item sees, the signed-in profile's choice ("auto", "match" or "xbox"; Library1, as
    // the runner calls above). controllerChoice answers with controllerChoiceAnswered: choice, pads ("match" or "xbox", what
    // the next launch gives) and why ("player", "package" or "kind"), all "" unless status is "ok" ("no_choice": the console
    // does not ask for this item) and the number the call returned, so a caller takes only its own answer.
    // controllerChoiceOfApp asks for exactly the Flatpak app `appId`, whichever installation its game prefers (a
    // launch, RUY-2303). setControllerChoice answers with controllerChoiceSet.
    Q_INVOKABLE int controllerChoice(const QString &id);
    Q_INVOKABLE int controllerChoiceOfApp(const QString &appId);
    Q_INVOKABLE void setControllerChoice(const QString &id, const QString &choice);

    // RUY-137: the signed-in profile's say over its games (Library1, `profile` as for the runner calls). Play
    // of game uses installation; installation b's game joins a's game (whose id stays); installation leaves
    // the link that put it in its game. Each answers with installationCallFinished (call: the Library1
    // method name), and itemsChanged follows when the list changed.
    Q_INVOKABLE void setPreferredInstallation(const QString &game, const QString &installation);
    Q_INVOKABLE void linkInstallations(const QString &a, const QString &b);
    Q_INVOKABLE void unlinkInstallation(const QString &installation);

    // RUY-1413, Play with (Library1, ADR-048 A13), the signed-in profile's (`profile` as for the runner calls).
    // playWith asks which app Play of ROM item `item` ("rom:<entry-id>") uses (playWithAnswered: app and origin
    // "item_all" | "item" | "system_all" | "system" | "only", both "" unless status is "ok"; "no_app" when none).
    // `item` may also be "system:<id>": the system's default, from the system layers only (A17.2; "invalid" for a
    // system the library does not know). playWithCandidates lists the apps that can play it
    // (for a ROM item also the .play ports made for it, kind "port"; else "emulator")
    // (playWithCandidatesListed: [{ app, name, kind, chosen, isDefault, origin }], origin only on the default's
    // record). setPlayWith stores app under key ("system:<id>" or "item:rom:<entry-id>"; app "" clears it) in
    // the profile's choices, or for every profile with allProfiles (a temporary guest gets "not_allowed"); it returns
    // the call's number, which its playWithSet carries. The answer to a profile that left never comes.
    Q_INVOKABLE void playWith(const QString &item);
    Q_INVOKABLE void playWithCandidates(const QString &item);
    Q_INVOKABLE quint64 setPlayWith(const QString &key, const QString &app, bool allProfiles);

    // RUY-2009: which ROM items a .play package that is not installed can use: `system` and `sha1s` are its playRomSystem and
    // playRomSha1s (Play's inspect record). Answers with romMatched; ask again on itemsChanged, which follows every list.
    Q_INVOKABLE void matchRom(const QString &system, const QStringList &sha1s);

    // RUY-1879: the signed-in profile's changes to its Home. Each answers with homeCallFinished (call: the Library1 method
    // name, target: the row or the item), and homeChanged follows once the changed Home was read again; nothing is
    // changed here before that. item: a game's id (or an installation's). A new pin is the last one; index is the place in
    // homeRows (hidden rows counted) or in pinnedIds, past the end is the last place.
    Q_INVOKABLE void setHomeRowHidden(const QString &row, bool hidden);
    Q_INVOKABLE void moveHomeRow(const QString &row, int index);
    Q_INVOKABLE void pinItem(const QString &item);
    Q_INVOKABLE void unpinItem(const QString &item);
    Q_INVOKABLE void movePin(const QString &item, int index);
    Q_INVOKABLE void setItemHidden(const QString &item, bool hidden);

    // RUY-1914: `page` has `view` (all of it; a key left out has its default) from now on, in `views` at once. One Library1 call
    // is on its way per page: what is set meanwhile waits, and only the last of it is sent. A view that cannot be stored
    // stays until the profile changes, and the log says so. Nothing for nobody.
    Q_INVOKABLE void setView(const QString &page, const QVariantMap &view);

    // rescanned follows when the service has read its files again.
    Q_INVOKABLE void rescan();
    // Asks for the item to be started. Only emits launchRequested; Shell.qml answers it with
    // Session.launch for the signed-in profile (T-386).
    Q_INVOKABLE void launch(const QString &id);
    // The Flatpak application id Session1.Launch takes for an item, or "" when the item has no
    // launch path through Session1 yet (a Steam game): the shell offers no Play for those (T-147).
    Q_INVOKABLE QString sessionAppId(const QString &id) const;
    // The Flatpak application ids of every installation of game `id` that Session1 can start (RUY-137): the
    // preferred one first, then the others in Library1's order; [] for none. The one answer for "is this game
    // running", whichever installation runs. A binding that calls it reads `items` too (as for itemForApp).
    Q_INVOKABLE QStringList sessionAppIds(const QString &id) const;
    // The record of an item, or an empty object.
    Q_INVOKABLE QVariantMap item(const QString &id) const;
    // The record of the item whose Flatpak application id (sessionAppId) is appId, or of the game that has an
    // installation with it (RUY-137), or an empty object. A binding that calls it reads `items` too, or it is
    // not evaluated again when the list changes (AppName).
    Q_INVOKABLE QVariantMap itemForApp(const QString &appId) const;

    // Tests only, and only with the mock backend (otherwise a no-op). scenario: "" (the default library), "empty" (nothing installed) or "unlisted" (the default items and one Flatpak app with no Store record) or "apps" (the default items and nine more apps, a few with art: the Apps section, RUY-1150) or "play" (the default items and one .play app with every field, RUY-852) or "unplayed" (the default
    // items, none with a last played time) or "art:<dir>" (the default items with pictures: art.tile and art.hero are
    // <dir>/<colour>.png, cycling red, blue, green, white, dark, redblue; T-281 screenshots) or "covers:<dir>" (sixteen games, one art role each in the shapes a cover card gets, RUY-1954) or
    // "home:<dir>" (those, four of them new and never played, RUY-1881) or "versions" (sixteen games and four ROM games, two of them versions of one long name, RUY-2182) or "steamonly" (the default Steam items alone) or
    // "collection" (2,000 games, most of them ROMs on 24 systems, RUY-1913).
    Q_INVOKABLE void resetMockForTests(const QString &scenario);
    // A list request whose reply (a snapshot of now) arrives after ms, and how many replies
    // (ListItems, ListRunners, GetHome, GetViews and SetView) are still due. No-ops with the D-Bus backend.
    Q_INVOKABLE void mockListDelayed(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // The service saw an app go (an uninstall finished, RUY-499): the item leaves the list and itemsChanged
    // follows, as Library1's ItemsChanged does. A no-op with the D-Bus backend.
    Q_INVOKABLE void mockRemoveItem(const QString &id);
    // Tests only, mock only (RUY-1986): the ROM items (installation ids) the port `port` can use from now on, in order, as
    // Library1 serves them after an import brought a copy or a removal took it; itemsChanged follows. A no-op with the
    // D-Bus backend. `labels` (an id to the package's label of that dump) are added to those the matches have already.
    Q_INVOKABLE void mockSetRomMatches(const QString &port, const QStringList &matches, const QVariantMap &labels = {});
    // Tests only, mock only (RUY-2075): the name of the game whose copy the port `port` plays (play_rom_name).
    Q_INVOKABLE void mockSetRomName(const QString &port, const QString &name);
    // Tests only, mock only (RUY-2330): the ROM items `roms` ("rom:<entry-id>") are at `location` ("internal" or a GameData1
    // location's id) from now on, and their files are there (`available`) or not; one itemsChanged follows.
    Q_INVOKABLE void mockSetRomPlace(const QStringList &roms, const QString &location, bool available);
    // Tests only, mock only (RUY-2009): the collection gets the ROM entry `id` ("rom:<entry-id>") of `system` whose file has
    // `sha1`, as after an import (`available` false: on an absent drive); and whether the service has read the collection
    // since it started (false: a port has no playRomMatches and matchRom answers "failed"). itemsChanged follows both.
    Q_INVOKABLE void mockAddRom(const QString &id, const QString &title, const QString &system, const QString &sha1,
                                bool available = true);
    Q_INVOKABLE void mockSetCollectionRead(bool read);
    // Tests only, mock only: a matchRom sent now, with the collection as it is now, whose answer takes ms.
    Q_INVOKABLE void mockMatchRomDelayed(const QString &system, const QStringList &sha1s, int ms);
    // Tests only, mock only: the app ids in the image's installation from now on. No-op with the D-Bus backend.
    Q_INVOKABLE void mockSetImageApps(const QStringList &appIds);
    // Tests only, mock only: the runners the mock lists from now on (maps as in runners), then a
    // ListRunners whose reply arrives after ms. No-ops with the D-Bus backend.
    Q_INVOKABLE void mockSetRunners(const QVariantList &runners, int ms = 0);
    // Tests only, mock only (RUY-905): what ResolveRunner answers for id and choice from now on
    // (resolution keys as resolveRunner's; "package" is the item's own fields too), and which runner
    // calls ("get", "set", "resolve") answer "failed" from now on ([] none). resetMockForTests ends both.
    Q_INVOKABLE void mockSetResolution(const QString &id, const QString &choice, const QVariantMap &resolution);
    // calls may also hold "playwith": PlayWith and PlayWithCandidates answer "failed" (RUY-1683), and
    // "setplaywith": SetPlayWith does and stores nothing (RUY-1818).
    // "getcontroller" and "setcontroller": the controller choice's (RUY-2340).
    Q_INVOKABLE void mockFailRunnerCalls(const QStringList &calls);
    // Tests only, mock only: play.json's controller_pads of the .play item `id` ("match" or "xbox", "" none) until
    // resetMockForTests.
    Q_INVOKABLE void mockSetControllerPads(const QString &id, const QString &pads);
    // Tests only, mock only (RUY-2303): GetControllerChoice answers after `ms` from now on, with what held when it was
    // asked (negative: never), until resetMockForTests.
    Q_INVOKABLE void mockControllerDelayMs(int ms);
    // Tests only, mock only (RUY-1684): which installation calls (Library1 names: "SetPreferredInstallation",
    // "LinkInstallations", "UnlinkInstallation") answer "failed" from now on ([] none); resetMockForTests ends it.
    // A no-op with the D-Bus backend.
    Q_INVOKABLE void mockFailInstallationCalls(const QStringList &calls);
    // Tests only, mock only (RUY-1683): an installed emulator app `appId` named `name` that declares `systems`,
    // announced as ItemsChanged (a candidate the mock Session does not know: its LaunchItem answers "unknown-app").
    Q_INVOKABLE void mockAddEmulator(const QString &appId, const QString &name, const QStringList &systems);
    // Tests only, mock only (RUY-1702): SetPlayWith's answer arrives after ms from now on (the choice is stored at
    // once, its reply is late); resetMockForTests ends it. A no-op with the D-Bus backend.
    Q_INVOKABLE void mockPlayWithSetDelayMs(int ms);
    // The same for PlayWith's answer: with a delay it comes after PlayWithCandidates' (the two may come in either order).
    Q_INVOKABLE void mockPlayWithDelayMs(int ms);
    // Mock only, for the mock Session (not QML): Library1 PlayWith's answer for `profile` and `item` now, as
    // ruya-session asks it at LaunchItem of a ROM (RUY-1683); nullopt with the D-Bus backend.
    std::optional<PlayWithAnswer> mockPlayWith(const QString &profile, const QString &item) const;
    // Tests only, mock only (RUY-1413): the profile ids the mock treats as temporary guests (Profiles1 ListGuests)
    // for setPlayWith's all-profiles rule. resetMockForTests ends it.
    Q_INVOKABLE void mockSetTemporaryGuests(const QStringList &guests);
    // Tests only, mock only (RUY-1879): a GetHome of `profile` whose reply (a snapshot of now) arrives after ms; which
    // Home calls (Library1 names, "GetHome" included) answer "failed" from now on ([] none); the rows ({ id, hidden })
    // `profile` has from now on, announced as HomeChanged. resetMockForTests ends all.
    Q_INVOKABLE void mockHomeDelayed(const QString &profile, int ms);
    // From now on ListItems gets no answer until this is ended (then the next one, mockListDelayed's too, answers), or
    // fails; resetMockForTests ends both.
    Q_INVOKABLE void mockHoldList(bool hold);
    Q_INVOKABLE void mockFailList(bool fail);
    // From now on `profile`'s first Steam read has not ended: its list is "reading" and has no Steam game, until this is
    // ended (itemsChanged follows) or the read fails (its list is read then, still without them). resetMockForTests ends both.
    Q_INVOKABLE void mockHoldFirstRead(const QString &profile, bool hold);
    Q_INVOKABLE void mockFailFirstRead(const QString &profile);
    // From now on GetHome gets no answer, until a mockHomeDelayed or this is ended (then the next one answers);
    // resetMockForTests ends it.
    Q_INVOKABLE void mockHoldHome(bool hold);
    Q_INVOKABLE void mockFailHomeCalls(const QStringList &calls);
    Q_INVOKABLE void mockSetHomeRows(const QString &profile, const QVariantList &rows);
    // Tests only, mock only (RUY-1914): a GetViews of `profile` whose reply (a snapshot of now) arrives after ms; from now on
    // GetViews gets no answer (then the next one, mockViewsDelayed's too, answers); which calls ("GetViews", "SetView")
    // answer "failed" ([] none); SetView has its effect and answers after ms. resetMockForTests ends all.
    Q_INVOKABLE void mockViewsDelayed(const QString &profile, int ms);
    Q_INVOKABLE void mockHoldViews(bool hold);
    Q_INVOKABLE void mockFailViewCalls(const QStringList &calls);
    Q_INVOKABLE void mockViewSetDelayMs(int ms);
    // Tests only, mock only: SetView as another caller makes it (its status), what the service has stored for `profile`, and how
    // many SetView calls it got since resetMockForTests.
    Q_INVOKABLE QString mockStoreView(const QString &profile, const QString &page, const QVariantMap &view);
    Q_INVOKABLE QVariantMap mockStoredViews(const QString &profile) const;
    Q_INVOKABLE int mockViewSetCalls() const;

signals:
    void itemsChanged();
    void availableChanged();
    void rescanned();
    void launchRequested(const QString &id, const QString &launchSpec);
    void runnersChanged();
    void consoleAppsChanged();
    // Every installed app id, each time InstalledApps answered "ok": what is not in it is not installed.
    void installedAppsListed(const QStringList &appIds);
    void profileChanged();
    // The choice signals are the signed-in profile's only.
    void runnerChoiceAnswered(const QString &id, const QString &status, const QString &choice);
    void runnerChoiceSet(const QString &id, const QString &choice, const QString &status);
    void runnerResolved(const QString &id, const QString &choice, const QString &status, const QVariantMap &resolution);
    // Library1 RunnerChoiceChanged for the signed-in profile (from any caller, ruya-session included).
    void runnerChoiceChanged(const QString &id, const QString &choice);
    void controllerChoiceAnswered(const QString &id, const QString &status, const QString &choice, const QString &pads,
                                  const QString &why, int ask);
    void controllerChoiceSet(const QString &id, const QString &choice, const QString &status);
    // Library1 ControllerChoiceChanged for the signed-in profile.
    void controllerChoiceChanged(const QString &id, const QString &choice);
    // The answer of an installation call of the signed-in profile (status: a Library1 status string).
    void installationCallFinished(const QString &call, const QString &status);
    // The Play with answers of the signed-in profile (status: a Library1 status string).
    void playWithAnswered(const QString &item, const QString &status, const QString &app, const QString &origin);
    void playWithCandidatesListed(const QString &item, const QString &status, const QVariantList &candidates);
    // Library1 MatchRom's answer: entries (the launcher's pick order; [] = no copy) only when status is "ok"; "failed": it
    // cannot be told now (the collection is not read yet, or the service is away).
    void romMatched(const QString &system, const QStringList &sha1s, const QString &status, const QStringList &entries);
    void playWithSet(const QString &key, const QString &app, bool allProfiles, const QString &status, quint64 call);
    // homeRows, pinnedIds, hiddenItemIds or homeLoaded changed.
    void homeChanged();
    // views or viewsLoaded changed.
    void viewsChanged();
    void itemsLoadedChanged();
    // The answer of a Home call of the signed-in profile (status: a Library1 status string). hidden: whether
    // SetHomeRowHidden or SetItemHidden was asked to hide (false: to show, and for every other call).
    void homeCallFinished(const QString &call, const QString &target, const QString &status, bool hidden);

private:
    // Asks for the signed-in profile's Home (nothing for nobody).
    void readHome();
    void setHome(const LibraryHome &home, bool loaded);
    // Asks for the signed-in profile's views (nothing for nobody).
    void readViews();
    void setViews(const LibraryViews &views, bool loaded);
    void sendView(const QString &profile, const QString &page);
    void setItemsLoaded(bool loaded);
    // The play record changed, or the wait for it ended: the items' times and order, then the Home that waited for it.
    void followUsage();

    // items, games, apps and recent from the last list. itemsChanged after every list, otherwise only when they differ.
    void rebuild(bool listed);
    // The runner calls name a .play installation (Library1); QML names the game. The game's preferred
    // installation for a game id, and the game whose preferred installation it is, from the last list
    // (any other id is passed through).
    QString installationOf(const QString &game) const;
    QString gameOf(const QString &installation) const;

    std::unique_ptr<LibraryBackend> m_backend;
    Usage *m_usage = nullptr;
    QList<LibraryItem> m_listed; // the last list, as Library1 sent it; after a profile change, what is every profile's
    QVariantList m_items;
    QVariantList m_games;
    QVariantList m_apps;
    QVariantList m_recent;
    QVariantList m_runners;
    void findConsoleApps();
    QStringList m_imageApps; // the app ids of the image's installation
    QStringList m_consoleApps;
    int m_lastControllerAsk = 0; // the number of the last controllerChoice call
    QString m_profile;
    LibraryHome m_home;
    QVariantList m_homeRows; // m_home.rows as QML sees them
    bool m_homeLoaded = false;
    LibraryViews m_views;
    bool m_viewsLoaded = true; // nobody's
    bool m_viewsFailed = false;  // the last read failed: a service that comes back is asked again
    // A view the player set that the service has not stored (yet): it wins over what GetViews says of the page.
    struct ViewWrite
    {
        LibraryView view;
        LibraryView sent;
        bool open = false; // the call with `sent` is on its way; else it failed
    };
    using ViewWrites = QMap<QPair<QString, QString>, ViewWrite>; // by profile and page
    ViewWrites m_viewWrites;
    bool m_itemsLoaded = false;
    std::optional<LibraryHome> m_waitingHome; // the profile's Home, read before its play record
    bool m_available = false;
    quint64 m_playWithCalls = 0; // the number of the last SetPlayWith
};
