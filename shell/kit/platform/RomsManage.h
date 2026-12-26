#pragma once

#include "DoorBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

namespace ruya::boxart {
class Loader;
}

// QML face of org.ruyaos.Platform1.RomsManage (RuyaPlatform, ADR-015 A3.1, ADR-048 A12), the manager door
// the ROM Manager app uses. Public and first-party only (every element tagged experimental, RUY-1390): on a
// console the service admits the image's manager apps alone, any other caller hears "not-allowed". One-to-one with
// the XML (Platform1Members.h): each method returns its call number and answers with <name>Finished(call,
// status, <its other out-arguments>); a status is the XML's word, unchanged; records are maps with the
// XML's keys (ManageEntry, Candidate, Location, Settings, ManageJob), ListSystems' and a member's
// structs maps by the XML's field names. The signals reach an app only after Lifecycle.registerInstance().
// Backend: RUYA_SERVICES (ServicesChoice.h), as Lifecycle.
// Beside the XML's members it has one of its own, artUrl(): OpenArt's fds as pictures (BoxArtLoader.h, ADR-048 A33.8).
class RomsManage : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit RomsManage(std::unique_ptr<DoorBackend> backend, QObject *parent = nullptr);
    ~RomsManage() override;

    static RomsManage *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isMock() const { return m_door.backend()->isMock(); }

    // filter: {system, ids, location, state}, each optional.
    Q_INVOKABLE int listEntries(const QVariantMap &filter, uint offset, uint limit);
    Q_INVOKABLE int listSystems();
    Q_INVOKABLE int candidates(const QString &id, const QString &query);
    // An admin's. fix: exactly one of {match} or {title}.
    Q_INVOKABLE int fixMatch(const QString &id, const QVariantMap &fix);
    // An admin's: files 1 to 500 entries under `system` in one call (ADR-048 A36). "ok" does not say that all were filed:
    // `kept` has {id, reason, twin, twin_title} for each one that was not, in the order of `ids`; `reason` is "duplicate"
    // (an entry of `system` has exactly the same member sha1s, whatever the file names: `twin`, `twin_title`; of two such
    // entries in `ids` the first is filed and the second is its duplicate, or takes its reason when the first fails),
    // "not-found" or "failed". `kept` is empty unless the status is "ok"; only then does it say what was not filed.
    Q_INVOKABLE int setSystem(const QStringList &ids, const QString &system);
    // Delete, an admin's request: the shell asks the player; manageResponse tells the outcome.
    Q_INVOKABLE int deleteEntries(const QStringList &ids);
    // An admin's requests about the games on drives (ADR-048 A42.1); `args` has no key yet: {}. Move: what listEntries'
    // `filter` takes goes to `location` ("internal" or an id of listLocations). AddLocation: the player chooses a drive.
    // RemoveLocation: the console forgets the drive's games, no file is deleted.
    Q_INVOKABLE int move(const QVariantMap &filter, const QString &location, const QVariantMap &args);
    Q_INVOKABLE int addLocation(const QVariantMap &args);
    Q_INVOKABLE int removeLocation(const QString &location, const QVariantMap &args);
    // A request: the shell's import sheet; args: {location}, optional.
    Q_INVOKABLE int startImport(const QVariantMap &args);
    // A request with no card (RUY-1416): the shell starts the game rom:<id> with its Play with app (with
    // none chosen yet, its picker first); manageResponse tells ok, not-found, no-app, unavailable or failed. No guest.
    Q_INVOKABLE int play(const QString &id);
    // Whether an installed app plays the entry, a port of this one game included (RUY-1817, ADR-048 A31). Only an "ok"
    // says so: any other status is no "no".
    Q_INVOKABLE int hasApp(const QString &id);
    // The default app of a system for the caller's profile: `name` "" when there is none, `chosen` when a player chose it
    // (else it is the only one), `installed` when an app plays the system. A port of one game never counts.
    Q_INVOKABLE int defaultApp(const QString &system);
    // A request: the shell's Play-with picker for the system; after manageResponse "ok" read defaultApp again. No guest.
    Q_INVOKABLE int chooseDefaultApp(const QString &system);
    Q_INVOKABLE int listLocations();
    Q_INVOKABLE int getSettings();
    // An admin's.
    Q_INVOKABLE int setSetting(const QString &key, const QVariant &value);
    Q_INVOKABLE int listJobs();
    Q_INVOKABLE int cancelJob(const QString &job);
    Q_INVOKABLE int importAvailable();
    // An admin's (RUY-1834): every box art file goes, the entries stay; entriesChanged names the entries
    // that had art in `changed`. Direct, no card.
    Q_INVOKABLE int deleteArtwork();

    // The box art of an entry as an Image source (CoverCard's `picture`), from the `id` and `art` of its
    // ManageEntry record; "" for an empty or malformed one. Opaque and good for this run of the app only: never
    // store or take it apart. The kit opens the pictures (OpenArt) in batches, for the cards that are there, asks
    // again after "busy" and "rate-limited" and keeps them in memory; the picture may be newer than the token. An
    // image error means "show the placeholder", which CoverCard does by itself. Ask for the URL each time you have read
    // the record: it stays the same while its cover is there, and is another one after a cover that could not be had,
    // so the same card asks again. No call of its own, so no signal.
    Q_INVOKABLE QString artUrl(const QString &id, const QString &token) const;

    // Tests only, and only with the mock (otherwise no-ops; MockRomsManageBackend.h has the collection and
    // the rules). mockFire(event, value): "entries-changed" ({added, removed, changed}), "job-changed" (a
    // ManageJob record), "locations-changed", "import-available" (a bool), "drive-location" ({state, id, name, free, ids}: a
    // location on a drive, `state` "present", "read-only", "absent" or "none", that holds the entries `ids`, unavailable while
    // it is absent; `id` (32 hex digits) tells several drives apart, what is left out stays as it was; sends LocationsChanged).
    // A "job-changed" that ends a move "ok" puts its games at their new place. False for an unknown event.
    // mockRole(role): "admin" (default), "standard" or "guest"; false for another word. mockAdmit(false):
    // the rest of the gate shuts the caller out (another profile is active, the app is no listed manager
    // app, "roms.manage" is denied). mockFail(member, status): a member answers `status` until
    // mockFail(member, ""). mockHold(member, true): its replies wait, in order, until mockHold(member, false) (the page
    // before a first answer; RUY-1609). mockKeep(ids): SetSystem files none of these entries, `kept` has them with the
    // reason "failed", until mockKeep([]) (RUY-1872). mockAnswer(status): the shell's answer to the open request; false when none
    // is open. mockOpenRequest(): its id, "" when none; mockOpenAction(): what it asks, {action, ids} as the shell is
    // shown it ("delete" its entries, "play" its one entry, "start-import" none; "choose-default-app" has its `system`
    // too), {} when none. mockReset(): all of it back to the start.
    // mockClear(): an empty collection (a first run's library; the mock starts with five entries), the
    // systems kept; EntriesChanged names the removed ids (RUY-1408). mockPut(records): adds or changes entries, each
    // a map with an `id` and any ManageEntry keys (a library of any size, an incomplete set: `available` false;
    // RUY-1409); mockRemove(ids): removes entries; both send EntriesChanged as the door does.
    // mockSetSystems(records): the door's systems become these `{id, name}` records (the systems file's order; a library
    // with the image's whole table of 100 and more systems, RUY-1876); the entries stay.
    // mockSetApps(item, names, chosen): the apps by title for "system:<id>", `chosen` the one a player chose ("" for none;
    // every system starts with the one app "Mock Emulator"), or for "rom:<id>" the ports made for that game, so a game can
    // have an app that its system lacks; false for an item or a choice the door would not know. An "ok" to a
    // "choose-default-app" chooses the system's first app that is not the chosen one (RUY-1817).
    // An entry with an `art` token (mockPut) has a cover: a small picture in a colour made of its id and token.
    // mockArt(id, kind): what OpenArt gives for it instead: "left-out", "newer" (the token "newer"), "broken" (no
    // picture), "huge" (over the kit's 1024 px), "300x200" (a cover of that size); "" the cover again. mockArtState(): {calls: the ids of each OpenArt
    // call since mockReset(), files: how many of the files it gave are open,
    // waiting: how many pictures wait for a call or its answer}.
    Q_INVOKABLE bool mockFire(const QString &event, const QVariant &value = QVariant());
    Q_INVOKABLE bool mockRole(const QString &role);
    Q_INVOKABLE void mockAdmit(bool admitted);
    Q_INVOKABLE void mockFail(const QString &member, const QString &status);
    Q_INVOKABLE void mockHold(const QString &member, bool hold);
    Q_INVOKABLE void mockKeep(const QStringList &ids);
    Q_INVOKABLE bool mockAnswer(const QString &status);
    Q_INVOKABLE QString mockOpenRequest() const;
    Q_INVOKABLE QVariantMap mockOpenAction() const;
    Q_INVOKABLE void mockReset();
    Q_INVOKABLE void mockClear();
    Q_INVOKABLE void mockPut(const QVariantList &records);
    Q_INVOKABLE void mockRemove(const QStringList &ids);
    Q_INVOKABLE void mockSetSystems(const QVariantList &records);
    Q_INVOKABLE bool mockSetApps(const QString &item, const QStringList &names, const QString &chosen = QString());
    Q_INVOKABLE void mockArt(const QString &id, const QString &kind);
    Q_INVOKABLE QVariantMap mockArtState() const;

signals:
    void listEntriesFinished(int call, const QString &status, const QVariantList &entries);
    void listSystemsFinished(int call, const QString &status, const QVariantList &systems);
    void candidatesFinished(int call, const QString &status, const QVariantList &candidates);
    void fixMatchFinished(int call, const QString &status);
    void setSystemFinished(int call, const QString &status, const QVariantList &kept);
    void deleteEntriesFinished(int call, const QString &status, const QString &request);
    void moveFinished(int call, const QString &status, const QString &request);
    void addLocationFinished(int call, const QString &status, const QString &request);
    void removeLocationFinished(int call, const QString &status, const QString &request);
    void startImportFinished(int call, const QString &status, const QString &request);
    void playFinished(int call, const QString &status, const QString &request);
    void hasAppFinished(int call, const QString &status, bool hasApp);
    void defaultAppFinished(int call, const QString &status, const QString &name, bool chosen, bool installed);
    void chooseDefaultAppFinished(int call, const QString &status, const QString &request);
    void listLocationsFinished(int call, const QString &status, const QVariantList &locations);
    void getSettingsFinished(int call, const QString &status, const QVariantMap &settings);
    void setSettingFinished(int call, const QString &status);
    void listJobsFinished(int call, const QString &status, const QVariantList &jobs);
    void cancelJobFinished(int call, const QString &status);
    void importAvailableFinished(int call, const QString &status, bool available);
    void deleteArtworkFinished(int call, const QString &status);

    // The outcome of the app's request (deleteEntries, startImport, play, chooseDefaultApp, move, addLocation,
    // removeLocation), always after its call answered the request id; job: the id of the job an "ok" startImport started,
    // and an "ok" move or addLocation when there was something to do, else "".
    void manageResponse(const QString &request, const QString &status, const QString &job);
    // Entry ids; all three empty: list again.
    void entriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed);
    void jobChanged(const QVariantMap &job);
    void locationsChanged();
    void importAvailableChanged(bool available);

private:
    template<typename Mock>
    Mock *mockBackend() const;
    // Sends a call of the app: DoorCalls::send, counted against the rate the box art shares with it.
    int send(const char *name, const QVariantList &args);

    DoorCalls m_door;
    ruya::boxart::Loader *m_art;
};
