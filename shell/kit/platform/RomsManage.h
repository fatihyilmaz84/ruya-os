#pragma once

#include "DoorBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

// QML face of org.ruyaos.Platform1.RomsManage (RuyaPlatform, ADR-015 A3.1, ADR-048 A12), the manager door
// the ROM Manager app uses. Public and first-party only (every element tagged experimental, RUY-1390): on a
// console the service admits the image's manager apps alone, any other caller hears "not-allowed". One-to-one with
// the XML (Platform1Members.h): each method returns its call number and answers with <name>Finished(call,
// status, <its other out-arguments>); a status is the XML's word, unchanged; records are maps with the
// XML's keys (ManageEntry, Candidate, Location, Settings, ManageJob), ListSystems' and a member's
// structs maps by the XML's field names. The signals reach an app only after Lifecycle.registerInstance().
// Backend: RUYA_SERVICES (ServicesChoice.h), as Lifecycle.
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
    // An admin's. fix: exactly one of {match}, {system} or {title}.
    Q_INVOKABLE int fixMatch(const QString &id, const QVariantMap &fix);
    // Delete, an admin's request: the shell asks the player; manageResponse tells the outcome.
    Q_INVOKABLE int deleteEntries(const QStringList &ids);
    // A request: the shell's import sheet; args: {location}, optional.
    Q_INVOKABLE int startImport(const QVariantMap &args);
    // A request with no card (RUY-1416): the shell starts the game rom:<id> with its Play with app (with
    // none chosen yet, its picker first); manageResponse tells ok, not-found or failed. No guest.
    Q_INVOKABLE int play(const QString &id);
    Q_INVOKABLE int listLocations();
    Q_INVOKABLE int getSettings();
    // An admin's.
    Q_INVOKABLE int setSetting(const QString &key, const QVariant &value);
    Q_INVOKABLE int listJobs();
    Q_INVOKABLE int cancelJob(const QString &job);
    Q_INVOKABLE int importAvailable();
    // An admin's (RUY-1834): every box art file goes, the entries stay; entriesChanged names the entries
    // that had art in `changed`. Direct, no card. (OpenArt is served but not bound: an fd needs a kit
    // image path.)
    Q_INVOKABLE int deleteArtwork();

    // Tests only, and only with the mock (otherwise no-ops; MockRomsManageBackend.h has the collection and
    // the rules). mockFire(event, value): "entries-changed" ({added, removed, changed}), "job-changed" (a
    // ManageJob record), "locations-changed", "import-available" (a bool); false for an unknown event.
    // mockRole(role): "admin" (default), "standard" or "guest"; false for another word. mockAdmit(false):
    // the rest of the gate shuts the caller out (another profile is active, the app is no listed manager
    // app, "roms.manage" is denied). mockFail(member, status): a member answers `status` until
    // mockFail(member, ""). mockHold(member, true): its replies wait, in order, until mockHold(member, false) (the page
    // before a first answer; RUY-1609). mockAnswer(status): the shell's answer to the open request; false when none
    // is open. mockOpenRequest(): its id, "" when none; mockOpenAction(): what it asks, {action, ids} as the shell is
    // shown it ("delete" its entries, "play" its one entry, "start-import" none), {} when none. mockReset(): all of it
    // back to the start.
    // mockClear(): an empty collection (a first run's library; the mock starts with five entries), the
    // systems kept; EntriesChanged names the removed ids (RUY-1408). mockPut(records): adds or changes entries, each
    // a map with an `id` and any ManageEntry keys (a library of any size, an incomplete set: `available` false;
    // RUY-1409); mockRemove(ids): removes entries; both send EntriesChanged as the door does.
    // mockSetSystems(records): the door's systems become these `{id, name}` records (the systems file's order; a library
    // with the image's whole table of 100 and more systems, RUY-1876); the entries stay.
    Q_INVOKABLE bool mockFire(const QString &event, const QVariant &value = QVariant());
    Q_INVOKABLE bool mockRole(const QString &role);
    Q_INVOKABLE void mockAdmit(bool admitted);
    Q_INVOKABLE void mockFail(const QString &member, const QString &status);
    Q_INVOKABLE void mockHold(const QString &member, bool hold);
    Q_INVOKABLE bool mockAnswer(const QString &status);
    Q_INVOKABLE QString mockOpenRequest() const;
    Q_INVOKABLE QVariantMap mockOpenAction() const;
    Q_INVOKABLE void mockReset();
    Q_INVOKABLE void mockClear();
    Q_INVOKABLE void mockPut(const QVariantList &records);
    Q_INVOKABLE void mockRemove(const QStringList &ids);
    Q_INVOKABLE void mockSetSystems(const QVariantList &records);

signals:
    void listEntriesFinished(int call, const QString &status, const QVariantList &entries);
    void listSystemsFinished(int call, const QString &status, const QVariantList &systems);
    void candidatesFinished(int call, const QString &status, const QVariantList &candidates);
    void fixMatchFinished(int call, const QString &status);
    void deleteEntriesFinished(int call, const QString &status, const QString &request);
    void startImportFinished(int call, const QString &status, const QString &request);
    void playFinished(int call, const QString &status, const QString &request);
    void listLocationsFinished(int call, const QString &status, const QVariantList &locations);
    void getSettingsFinished(int call, const QString &status, const QVariantMap &settings);
    void setSettingFinished(int call, const QString &status);
    void listJobsFinished(int call, const QString &status, const QVariantList &jobs);
    void cancelJobFinished(int call, const QString &status);
    void importAvailableFinished(int call, const QString &status, bool available);
    void deleteArtworkFinished(int call, const QString &status);

    // The outcome of the app's request (deleteEntries, startImport, play), always after its call answered the
    // request id; job: the import job's id for an "ok" startImport, else "".
    void manageResponse(const QString &request, const QString &status, const QString &job);
    // Entry ids; all three empty: list again.
    void entriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed);
    void jobChanged(const QVariantMap &job);
    void locationsChanged();
    void importAvailableChanged(bool available);

private:
    template<typename Mock>
    Mock *mockBackend() const;

    DoorCalls m_door;
};
