#pragma once

#include "LibraryBackend.h"
#include "MockHomeLayout.h"

#include <QHash>
#include <QPair>
#include <QSet>

#include <functional>

// In-memory library: ten items (Steam and Flatpak, games and apps), in the
// order of the contract. The scenario "empty" has no item. rescan() answers and changes nothing.
// Steam items are per profile (ADR-045): the mock's three profiles (p1 Player One, p2 Ada, p3 Sam) and
// nobody ("") have the Steam games, a profile made later (p4 on) has none. Every first read has ended
// (ADR-065) but those a test holds.
// Games (RUY-137): the items are installations; ListItems groups them into games as Library1 does, by the
// asking profile's links (kept per profile in memory), with the fixed order (.play, Flatpak, Steam, id), the
// preferred installation and the title suggestions. No mock source declares another source's id, so there
// is no grouping by key.
class MockLibraryBackend final : public LibraryBackend
{
    Q_OBJECT

public:
    explicit MockLibraryBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    // When the scenario's items were last played, by item id, but for Steam's: like Library1, the mock serves a last_played
    // for Steam games only; the others' times are the play record's (Library hands them to the mock Usage, RUY-2120).
    QHash<QString, qint64> playRecord() const { return m_playRecord; }
    void listItems(const QString &profile) override;
    // Tests only: ask for the list, but deliver the reply (a snapshot of now) after ms.
    void listItemsDelayed(const QString &profile, int ms);
    int pendingReplies() const { return m_pending; }
    void rescan(const QString &profile) override;
    // RUY-959. The runners: the image's pinned GE-Proton and Wine until setRunners. A choice is taken for a
    // .play item only ("unknown", "not_play", "invalid" as Library1 answers), kept per profile in
    // memory; "package" removes it. resolveRunner answers a choice from the mock's table for the item
    // (what the launcher answers for such a package against the pinned runners, RUY-905), else with the
    // item's own runner fields (the mock has no launcher to resolve with).
    void listRunners() override;
    void listImageApps() override;
    void getRunnerChoice(const QString &profile, const QString &id) override;
    void setRunnerChoice(const QString &profile, const QString &id, const QString &choice) override;
    void resolveRunner(const QString &id, const QString &choice) override;
    // RUY-2340, by Library1's rule: the player, the package (setControllerPads), the kind of game. A .play item with a
    // runner, or a refusal of one, is a Windows game; an app addEmulator or "playwith" gave systems is an emulator. The mock
    // lists no Steam client and no launcher of Windows games.
    void getControllerChoice(int ask, const QString &profile, const QString &id) override;
    void setControllerChoice(const QString &profile, const QString &id, const QString &choice) override;
    void setPreferredInstallation(const QString &profile, const QString &game, const QString &installation) override;
    void linkInstallations(const QString &profile, const QString &a, const QString &b) override;
    void unlinkInstallation(const QString &profile, const QString &installation) override;
    // RUY-1413, Play with, by Library1's rules: the candidates of a ROM item are the mock's installed emulator apps
    // that declare its system (the "playwith" scenario has two) and the ports made for it (the "romports" one's), the
    // choices are kept per profile and in one all-profiles layer in memory, and resolution is item (all profiles, then the profile's), system (likewise),
    // the only candidate. A system is known when a mock ROM item or emulator names it.
    void playWith(const QString &profile, const QString &item) override;
    void playWithCandidates(const QString &profile, const QString &item) override;
    // By the entries addRom gave a SHA-1: the package's list first, then the lowest id (the mock has no disc sets here).
    void matchRom(const QString &system, const QStringList &sha1s) override;
    // MatchRom of the collection as it is now, answered after ms.
    void matchRomDelayed(const QString &system, const QStringList &sha1s, int ms);
    void setPlayWith(const QString &profile, const QString &key, const QString &app, bool allProfiles,
                     quint64 call) override;
    // RUY-1879, Home, by Library1's rules (MockHomeLayout), kept per profile in memory. What the profile's list does not
    // hold is gone: the mock's reads are always complete.
    void getHome(const QString &profile) override;
    void setHomeRowHidden(const QString &profile, const QString &row, bool hidden) override;
    void moveHomeRow(const QString &profile, const QString &row, uint index) override;
    void pinItem(const QString &profile, const QString &item) override;
    void unpinItem(const QString &profile, const QString &item) override;
    void movePin(const QString &profile, const QString &item, uint index) override;
    void setItemHidden(const QString &profile, const QString &item, bool hidden) override;
    // RUY-1914, the library views, by Library1's rules (validView), kept per profile in memory.
    void getViews(const QString &profile) override;
    void setView(const QString &profile, const QString &page, const LibraryView &view) override;
    // Tests only: a GetViews of `profile` whose reply (a snapshot of now) arrives after ms.
    void getViewsDelayed(const QString &profile, int ms);
    // Tests only: SetView as another caller makes it (viewsChanged follows a change): its status.
    QString storeView(const QString &profile, const QString &page, const LibraryView &view);
    LibraryViews storedViews(const QString &profile) const { return m_views.value(profile); }
    // Tests only, until reset(): GetViews gets no answer; these calls ("GetViews", "SetView") answer "failed" and change
    // nothing; SetView answers (and has its effect) after ms. And how many SetView calls came since reset().
    void holdViews(bool hold) { m_holdViews = hold; }
    void setFailingViewCalls(const QStringList &calls) { m_failingViews = calls; }
    void setViewSetDelayMs(int ms) { m_viewSetDelayMs = ms; }
    int viewSetCalls() const { return m_viewSetCalls; }
    // Tests only: a GetHome of `profile` whose reply (a snapshot of now) arrives after ms.
    void getHomeDelayed(const QString &profile, int ms);
    // Tests only: these Home calls (Library1 names, "GetHome" included) answer "failed" and change nothing until the
    // list is changed or the mock is reset; an empty list ends it.
    void setFailingHomeCalls(const QStringList &calls) { m_failingHome = calls; }
    // Tests only: `profile` has these rows from now on (an app's row, or one no service knows), announced as HomeChanged.
    void setHomeRows(const QString &profile, const QList<LibraryHomeRow> &rows);
    // PlayWith's answer computed now, as playWith delivers it: the mock Session's resolver of a ROM's app (RUY-1683).
    PlayWithAnswer playWithAnswer(const QString &profile, const QString &item) const;
    // Tests only: an installed emulator app that declares `systems` (a candidate the mock Session may not know,
    // as after an uninstall Library1 has not seen yet), announced as ItemsChanged. An app that is there already keeps its
    // item and now declares them (a port that does).
    void addEmulator(const QString &appId, const QString &name, const QStringList &systems);
    // Tests only: the profile ids that are temporary guests (setPlayWith with allProfiles answers "not_allowed").
    void setTemporaryGuests(const QStringList &guests) { m_temporaryGuests = guests; }
    // Tests only: the app ids of the image's installation from now on, announced as InstalledAppsChanged.
    void setImageApps(const QStringList &appIds);
    // Tests only: the runners ListRunners answers from now on, and a ListRunners reply after ms.
    void setRunners(const QList<LibraryRunner> &runners) { m_runners = runners; }
    void listRunnersDelayed(int ms);
    // Tests only: what resolveRunner answers for id and choice from now on; for "package" also the item's
    // own runner fields (and the list changes, as after a rescan).
    void setResolution(const QString &id, const QString &choice, const LibraryResolution &resolution);
    // Tests only: these runner calls ("get", "set", "resolve"; "playwith": PlayWith and PlayWithCandidates, RUY-1683)
    // answer "failed" (Library1 did not answer)
    // until the list is changed or the mock is reset; an empty list ends it.
    void setFailingRunnerCalls(const QStringList &calls) { m_failing = calls; }
    // Tests only, until reset(): play.json's controller_pads of the .play item `id` ("" none).
    void setControllerPads(const QString &id, const QString &pads) { m_controllerPads[id] = pads; }
    // getControllerChoice answers after `ms` from now on, with what held when it was asked (negative: never).
    void setControllerDelayMs(int ms) { m_controllerDelayMs = ms; }
    // Tests only (RUY-1684): these installation calls (Library1 names: "SetPreferredInstallation",
    // "LinkInstallations", "UnlinkInstallation") answer "failed" and change nothing until the list is changed or
    // the mock is reset; an empty list ends it.
    void setFailingInstallationCalls(const QStringList &calls) { m_failingInstallation = calls; }
    // Tests only: GetHome (ListItems) gets no answer; ListItems fails. Until ended or reset().
    void holdHome(bool hold) { m_holdHome = hold; }
    void holdList(bool hold) { m_holdList = hold; }
    void setFailingList(bool fail) { m_failList = fail; }
    // Tests only: the first Steam read of `profile` has not ended (its list is "reading", without its Steam games) until
    // this is ended, or ends now as a failure ("ok", still without them); itemsChanged follows an end. Until reset().
    void holdFirstRead(const QString &profile, bool hold);
    void failFirstRead(const QString &profile);
    // Tests only: SetPlayWith answers after ms (a Back before the answer, RUY-1702) until reset().
    void setPlayWithSetDelayMs(int ms) { m_playWithSetDelayMs = ms; }
    // Tests only: PlayWith answers after ms, so after PlayWithCandidates, until reset().
    void setPlayWithDelayMs(int ms) { m_playWithDelayMs = ms; }

    // Tests only. scenario: "", "empty", "unplayed" or "art:<dir>" (the default items, each with
    // art.tile and art.icon = a picture of <dir>, see mockArtPath), or "installations" (the default items
    // and a .play "Turbo Racer", the title of the Flatpak one, never played: RUY-137), or "roms" (the default
    // items unplayed and two ROM entries, a two-disc set and an unavailable cartridge: RUY-144), or "playwith" (the
    // "roms" scenario and two emulator apps: DuckStation plays psx, Mednafen psx and snes; RUY-1413), or
    // "covers:<dir>" (sixteen games with one art role each: the shapes a cover card gets, RUY-1954), or
    // "home:<dir>" (those, four of them new and never played: Home's three rows, RUY-1881), or "steamonly" (the default
    // Steam items and nothing else). Every scenario
    // lists the pinned runner again and forgets the runner choices, the links, the preferences, the Play with choices,
    // the temporary guests, the Homes and the library views.
    void reset(const QString &scenario);
    // Tests only: drops the item and announces the change (Library1's ItemsChanged after an app went). A Flatpak app
    // was removed: what the profiles chose about it goes too, as in Library1 (ADR-064, "Removed apps").
    void removeItem(const QString &id);
    void setRomMatches(const QString &port, const QStringList &matches, const QVariantMap &labels);
    void setRomName(const QString &port, const QString &name);
    void setRomPlace(const QStringList &roms, const QString &location, bool available);
    void addRom(const QString &id, const QString &title, const QString &system, const QString &sha1, bool available);
    void setCollectionRead(bool read);
    // The mock Store removed this Flatpak app: the mock Library drops its item, as the real one does once it rescans (RUY-524).
    static void flatpakUninstalled(const QString &appId);

    ~MockLibraryBackend() override;

private:
    // Forgets the Flatpak item id, the app app, which is gone: its runner choices, its place in links, its preferences, its
    // Play with choices, its pins and its hidden marks, of every profile.
    void forgetApp(const QString &id, const QString &app);
    // The Library1 status of a choice call for id ("ok" when it is a .play item).
    QString choiceStatus(const QString &profile, const QString &id) const;

    // The installations `profile` sees: Steam items only while it has them and they are read.
    QList<LibraryItem> installationsOf(const QString &profile) const;
    // The games of profile's installations under its links and preferences, in the contract's order.
    QList<LibraryItem> gamesOf(const QString &profile) const;
    // An installation call's answer, one event-loop turn later, after itemsChanged when the profile's
    // list changed.
    void answerInstallationCall(const QString &profile, const QString &call, const QString &status, bool changed);
    // The installations profile's Home calls know, with the games they are in (its links' missing ones too).
    MockHomeLayout::Holders homeHolders(const QString &profile) const;
    // As Library1, before a change of profile's links or preferences: its Home is settled while the links still say
    // which game a gone installation was in.
    void settleHome(const QString &profile);
    // A Home setter: change (its answer a Library1 status) on the profile's settled layout, stored when "ok", and the
    // answer one event-loop turn later, after homeChanged when what GetHome answers changed.
    void changeHome(const QString &profile, const QString &call, const QString &target, bool hidden,
                    const std::function<QString(MockHomeLayout &, const MockHomeLayout::Holders &)> &change);
    // Play with: ROM item id's record (nullptr when the mock has no such ROM) and its system (""), the candidates for a
    // ROM item or a "system:<id>" (the system's apps, then the ROM's ports, each by name, then app id), whether a system is known, and the app Play uses with its origin ({"", ""} when none).
    const LibraryItem *romItem(const QString &item) const;
    QString romSystemOf(const QString &item) const;
    // The system a read call asks about: the ROM's, or the id of a "system:<id>" item (ADR-048 A17.2).
    QString playWithSystemOf(const QString &item) const;
    QList<LibraryCandidate> candidatesFor(const QString &item) const;
    bool knownSystem(const QString &system) const;
    QPair<QString, QString> resolvePlayWith(const QString &profile, const QString &item, const QString &system,
                                            const QList<LibraryCandidate> &candidates, bool systemOnly) const;
    // The status of a read call for profile and item ("ok" when it is a ROM item of the mock or a system it knows).
    QString playWithStatus(const QString &profile, const QString &item) const;

    QHash<QString, qint64> m_playRecord;
    QList<LibraryItem> m_items; // every installed item, Steam ones included
    QList<LibraryRunner> m_runners;
    QStringList m_imageApps;
    // What the kind of game gives ("match" or "xbox"); "" for an item without a choice.
    QString controllerPadsOfKind(const LibraryItem &item) const;
    // The status of a controller call for profile and id.
    QString controllerStatus(const QString &profile, const QString &id) const;

    QMap<QString, QMap<QString, QString>> m_choices; // profile -> item id -> choice
    QMap<QString, QMap<QString, QString>> m_controllers; // profile -> item id -> "match" or "xbox"
    QMap<QString, QString> m_controllerPads;             // item id -> its package's controller_pads
    int m_controllerDelayMs = 0;                         // setControllerDelayMs
    QMap<QString, QMap<QString, LibraryResolution>> m_resolutions; // item id -> choice -> answer
    QStringList m_failing;                           // runner calls that answer "failed"
    QStringList m_failingInstallation;               // installation calls that answer "failed"
    bool m_holdHome = false;                         // GetHome gets no answer
    bool m_holdList = false;                         // ListItems gets no answer
    bool m_failList = false;                         // ListItems fails
    QStringList m_sameKey;                           // installations that are one game by their key, the game's id first
    QSet<QString> m_heldReads;                       // profiles whose first Steam read has not ended
    QSet<QString> m_failedReads;                     // profiles whose Steam read failed
    int m_playWithSetDelayMs = 0;                    // how late SetPlayWith answers
    int m_playWithDelayMs = 0;                       // how late PlayWith answers
    QMap<QString, QMap<QString, QStringList>> m_links;  // profile -> anchor -> the installations linked to it
    QMap<QString, QMap<QString, QString>> m_preferred;  // profile -> game id -> installation
    QMap<QString, QString> m_versions;                  // installation id -> its display version
    QSet<QString> m_unavailable;                        // installations whose files are absent (a ROM on MockDrive)
    QHash<QString, QString> m_places;                   // a ROM's installation id -> its location (setRomPlace)
    QMap<QString, QString> m_romSha1;                   // ROM item id -> its primary SHA-1 (addRom)
    bool m_collectionRead = true;                       // Library1 has read the collection since it started
    QMap<QString, QStringList> m_emulates;              // emulator app id -> the systems it declares
    QMap<QString, QMap<QString, QString>> m_playWith;   // profile -> Play with key -> app
    QMap<QString, QString> m_playWithAll;               // the all-profiles layer: key -> app
    QStringList m_temporaryGuests;
    QMap<QString, MockHomeLayout> m_homes;              // profile -> its Home
    QStringList m_failingHome;                          // Home calls that answer "failed"
    QMap<QString, LibraryViews> m_views;                // profile -> its library views
    QStringList m_failingViews;                         // view calls that answer "failed"
    bool m_holdViews = false;                           // GetViews gets no answer
    int m_viewSetDelayMs = 0;                           // how late SetView answers
    int m_viewSetCalls = 0;
    int m_pending = 0; // ListItems, ListRunners, GetHome, GetViews and SetView replies not delivered yet
};
