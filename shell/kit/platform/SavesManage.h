#pragma once

#include "DoorBackend.h"

#include <QObject>
#include <QQmlEngine>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

class MockSavesManageBackend;

// QML face of org.ruyaos.Platform1.SavesManage (RuyaPlatform, ADR-067 point 4, RUY-2208), the saves door the Saves app
// uses. Public and first-party only (every element tagged experimental): on a console the service admits the image's Saves
// app alone, any other caller hears "not-allowed". Every answer is of the profile the app runs in. One-to-one with the
// XML (Platform1Members.h): each method returns its call number and answers with <name>Finished(call, status, <its other
// out-arguments>); a status is the XML's word, unchanged; records are maps with the XML's keys, and a key the XML calls
// absent is not in the map. `title`, `progress`, `app_name`, `app_version`, `system` and `slot` are another app's words: show them
// with Text.PlainText. A word the XML does not list may come: take it as a general one. The signals reach an app
// only after Lifecycle.registerInstance(). What each status means and when to ask again:
// docs/developers/saves-manager-door.md. Backend: RUYA_SERVICES (ServicesChoice.h), as Lifecycle.
class SavesManage : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit SavesManage(std::unique_ptr<DoorBackend> backend, QObject *parent = nullptr);

    static SavesManage *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isMock() const { return m_door.backend()->isMock(); }

    // A page is `limit` (at most 500) records from `offset` on; `total` counts all.
    // SavedGame records, newest first; every SavesApp and the SavesSummary come with every page, so one call opens the app.
    Q_INVOKABLE int listGames(uint offset, uint limit);
    // SaveSlot records: what the game has now.
    Q_INVOKABLE int listSlots(const QString &game, uint offset, uint limit);
    // SaveVersion records, newest first; `slots` is a list of VersionSlot records.
    Q_INVOKABLE int listVersions(const QString &game, uint offset, uint limit);
    // The app's versions whose record cannot be read: no game lists them.
    Q_INVOKABLE int listDamaged(const QString &app, uint offset, uint limit);
    Q_INVOKABLE int listJobs();
    // "Keep a copy now": a job; its record names the version, and setKept(version, false) undoes it.
    Q_INVOKABLE int keep(const QString &game);
    // The console keeps the version for good, or no longer does. A job.
    Q_INVOKABLE int setKept(const QString &version, bool kept);

    // Tests only, and only with the mock (otherwise no-ops; MockSavesManageBackend.h has the saves it starts with).
    // mockFire(event, value): "games-changed" (a list of game ids, [] for "read everything again"), "job-changed" (a
    // SavesJob record); false for an unknown event. mockAdmit(false): the gate shuts the caller out (another profile is
    // active, a temporary guest, no listed app, "saves.manage" is denied). mockFail(member, status): a member answers
    // `status` until mockFail(member, ""). mockHold(member, true): its replies wait, in order, until
    // mockHold(member, false). mockState(state, on): "listing" (the saves are still being read), "unread" (they could not be
    // read), "low-disk", and of Turbo Racer's app "interrupted", "versions-unknown" and "slots-not-listed"; false for an
    // unknown state. mockClear(): no saves at all. mockReset(): all of it back to the start.
    Q_INVOKABLE bool mockFire(const QString &event, const QVariant &value = QVariant());
    Q_INVOKABLE void mockAdmit(bool admitted);
    Q_INVOKABLE void mockFail(const QString &member, const QString &status);
    Q_INVOKABLE void mockHold(const QString &member, bool hold);
    Q_INVOKABLE bool mockState(const QString &state, bool on);
    Q_INVOKABLE void mockClear();
    Q_INVOKABLE void mockReset();

signals:
    void listGamesFinished(int call, const QString &status, uint total, const QVariantList &games, const QVariantList &apps,
                           const QVariantMap &summary);
    void listSlotsFinished(int call, const QString &status, uint total, const QVariantList &gameSlots);
    void listVersionsFinished(int call, const QString &status, uint total, const QVariantList &versions);
    void listDamagedFinished(int call, const QString &status, uint total, const QVariantList &versions);
    void listJobsFinished(int call, const QString &status, const QVariantList &jobs);
    void keepFinished(int call, const QString &status, const QString &job);
    void setKeptFinished(int call, const QString &status, const QString &job);

    // What a list says of these games is another now; none: read everything again, the jobs too.
    void gamesChanged(const QStringList &games);
    void jobChanged(const QVariantMap &job);

private:
    MockSavesManageBackend *mockBackend() const;

    DoorCalls m_door;
};
