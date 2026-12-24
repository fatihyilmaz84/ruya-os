#pragma once

#include "MockManagerDoor.h"

#include <QSet>
#include <QVariantMap>

// org.ruyaos.Platform1.SavesManage as ruya-platform serves it (services/ruya-platform/src/saves_manage.rs), over the
// saves the developer mock has too (services/ruya-platform/src/mock/saves.rs), one of everything the Saves app shows:
// - "Turbo Racer" with three saves (slot2 damaged), a state, and three versions: of its last run, one the player keeps, one
//   a newer console made; "Turbo Racer Demo" of the same app, whose saves the player deleted;
// - "Moon Quest" of an app that runs: Keep is "running";
// - "Block Town", an app's whole data as one block, with no room for another version (Keep's job fails with "no-space") and a
//   version whose record cannot be read (ListDamaged);
// - "Old Friend", of an app that was removed: no app_name, and only a version is left.
// Keep and SetKept change it: the job is told queued, then finished, and GamesChanged names the game.
// The gate, the scripted answers and the signals' rule are MockManagerDoor's.
class MockSavesManageBackend final : public MockManagerDoor
{
    Q_OBJECT

public:
    explicit MockSavesManageBackend(MockDoorConnection *connection, QObject *parent = nullptr);

    void call(int call, const ruya::platform1::Member &member, const QVariantList &args) override;

    // Tests only.
    // "games-changed" (value: a list of game ids; more than 500 send none), "job-changed" (value: a SavesJob record, kept by
    // its id). False for an unknown event.
    bool fire(const QString &event, const QVariant &value);
    // Switches what passes, or is rare, on or off; a change sends gamesChanged([]). The developer mock's SetSavesState has the
    // same words (api/dbus/org.ruyaos.Platform1Mock.xml):
    // "listing": the saves are still being read, so there is none yet; "unread": they could not be read; "low-disk"; and of
    // Turbo Racer's app "interrupted" (Keep and SetKept say so too), "versions-unknown" (a job fails with
    // "too-many") and "slots-not-listed". Its "starting" is setFailure(member, "failed") here. False for an unknown state.
    bool setState(const QString &state, bool on);
    // No saves and no versions, and no state: a first run.
    void clear();
    void reset();

private:
    // Whether `state` is on for `app`; those of an app are Turbo Racer's.
    bool is(const QString &state, const QString &app) const;
    QString handle(const QString &name, const QVariantList &args, QVariantList &values);
    // A job about `version` of `game` (each "" when not known) that ran and ended: "" well, else why not. Its id.
    QString ran(const QString &kind, const QString &game, const QString &app, const QString &version, const QString &why);
    void putJob(const QVariantMap &job);
    void sendGamesChanged(QStringList games);
    QVariantMap *find(QList<QVariantMap> &records, const QString &id);
    QVariantMap gameRecord(const QVariantMap &game) const;
    QVariantList appRecords() const;
    double versionBytes() const;

    // Each game and version is its record, with what is counted when it is listed left out; a game has its `slots` beside,
    // a version its `game` ("" when damaged) and its `app`.
    QList<QVariantMap> m_games;
    QList<QVariantMap> m_versions;   // newest first
    QList<QVariantMap> m_jobs;
    QSet<QString> m_states;          // setState()'s that are on
    int m_made = 0;                  // versions and jobs made since the start
};
