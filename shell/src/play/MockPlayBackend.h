#pragma once

#include "PlayBackend.h"

#include <QSet>
#include <QTimer>

#include <functional>

// In-memory ruya-play (the service is RUY-100, not built yet): follows api/dbus/org.ruyaos.Play1.xml,
// method statuses and job statuses included. One drive ("vol-stick", "Game disk") with 16 packages, each
// a fixture for one outcome:
//   starhopper    a Wine game with a full permission set, developer tier, key new      -> ok
//   pixelforest   a native game, official tier, key same, build 3 (build 2 installed) -> ok
//   homebrew      unverified                      -> needs-developer-mode (ok with developer mode on)
//   oldbad        developer tier, on the block list                                    -> revoked
//   broken        hash mismatch and a missing file (05 §4.5)                           -> invalid-package
//   rawaccess     high-risk permissions (all devices, devel)                           -> ok
//   rawofficial   the same requests, official tier: gate admin-pin                           -> ok
//   rawunverified unverified with a high-risk request: no gate, ceiling.refused           -> invalid-package
//   impostor      the id is installed under another key                                -> different-developer
//   tampered      changed after it was signed                                          -> bad-signature
//   future        format.too_new                                                       -> unsupported
//   hugegame      bigger than the free space                                           -> disk-full
//   flaky         fails while committing                                               -> failed
//   offlinegame   its platform needs the network and there is none                     -> offline
//   pongremix     needs the player's own copy of a game (requires.rom)                  -> ok
//   unbuilt       no play.files: never built, the record names no game                  -> invalid-package
// A remove (RUY-816) of an installed app is a job of the same queue, phase "removing"; it forgets the
// installed build. An install over an installed build keeps that build (RUY-1245): GetPrevious names it
// (version "1.<build>.0"; for pixelforest the diff of its fixture, reversed), and a rollback is a job
// (staging, verifying, committing, installing; cancel until committing) that makes it the installed build
// again and keeps nothing.
// The running-app guard (RUY-1265): an install, a remove or a rollback of an app the test marks running
// (setRunning) ends "app-running" at its point of no return, asked then and not when it was queued: an install or a
// rollback at 50 % (before committing), a remove at its first step (before Flatpak starts).
// A job is one queue entry: the first runs, in 5 percent steps every 100 ms (10 ms with
// RUYA_MOCK_FAST=1), through the phases staging (0-19), verifying (20-39), vetting-art (40-54),
// committing (55-69) and installing (70-100); a failing fixture ends in the phase its cause belongs
// to. Cancel works until committing. The job signals go through the same JobBook as the D-Bus
// client's, under job names of its own.
class MockPlayBackend final : public PlayBackend
{
    Q_OBJECT

public:
    explicit MockPlayBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void listSources() override;
    void inspect(const QString &path) override;
    void install(const QString &path, bool adminApproved) override;
    void verify(const QString &appId) override;
    void remove(const QString &appId, bool adminApproved) override;
    void readPrevious(const QString &appId) override;
    void rollback(const QString &appId, bool adminApproved) override;
    void cancel(const QString &key) override;
    void readDeveloperMode() override;
    void requestDeveloperMode(bool on, bool adminApproved) override;
    void listJobs() override { listJobsDelayed(0); }

    // Tests only.
    void reset();
    // The drive is mounted / unmounted (SourcesChanged follows).
    void setDriveMounted(bool mounted);
    void setDeveloperMode(bool on);
    bool developerMode() const { return m_developerMode; }
    // Installed payload of this app no longer matches its file table: a verify ends invalid-package.
    void corruptInstalled(const QString &appId);
    void setInstalled(const QString &appId, uint build) { m_installed.insert(appId, build); }
    // The installed app keeps `build` for a rollback.
    // `version`: the kept build's text when it is not the fixtures' "1.<build>.0".
    void setPrevious(const QString &appId, uint build, const QString &version = {})
    {
        m_previous.insert(manifestIdOf(appId), build);
        m_previousVersion = version;
    }
    // The app "play.<id>" runs (Session1 lists it) or no longer does.
    void setRunning(const QString &appId, bool running);
    void pauseJobs(bool paused);
    // The running job stands still once it has reported this percent (it then needs pauseJobs(false)).
    void pauseAtPercent(int percent) { m_pauseAt = percent; }
    // The next call of any method answers "failed" (an internal error of the service).
    void failNext() { m_failNext = true; }
    // The service went away: running and queued jobs vanish without a JobFinished.
    void loseService();
    // A ListJobs answered (the table as it is now) after `ms`, and one that fails.
    void listJobsDelayed(int ms);
    // One answered (the table as it is now) between the next ending job's last record and its JobFinished.
    void listJobsAsAJobEnds();
    void listJobsFailing();
    // The service is back: read the sources and the job table again.
    void regainService();
    // The shell restarted: its own bookkeeping of jobs is gone, the service's jobs run on, and the
    // job table is read again.
    void restartShell();
    static QString pathOf(const QString &fixture);

private:
    struct Fixture;
    struct Job
    {
        QString key;
        QString kind; // "install" | "verify" | "remove" | "rollback"
        QString jobId;
        QString app;
        QString name; // the app's display name, "" when no fixture has the id
        QString path;
        int percent = 0;
        int failAt = 101;     // percent at which it ends with failStatus
        QString failStatus;
    };

    static const QList<Fixture> &fixtures();
    const Fixture *fixtureAt(const QString &path) const;
    PlayInfo infoOf(const Fixture &f) const;
    QString verdictOf(const Fixture &f) const;
    bool failing(const QString &op, const QString &key);
    void answerLater(const QString &op, const QString &key, const QString &status);
    void startJob(const QString &op, const QString &key, const QString &kind, const QString &app,
                  const QString &path, int failAt, const QString &failStatus);
    void step();
    void finish(const Job &job, const QString &status, const QString &reason = QString());
    static QString phaseAt(int percent);
    // The phase a job reports at its percent: a verify only "verifying", a remove only "removing", a rollback
    // no "vetting-art".
    static QString phaseOf(const Job &job);
    // The percent at which a job passes its point of no return, where the running-app guard asks; -1 for a verify.
    static int noReturnPercent(const Job &job);
    // "play.<id>" -> "<id>" (an id without the prefix stays as it is).
    static QString manifestIdOf(const QString &appId);
    const Fixture *fixtureOf(const QString &manifestId) const;
    QList<StoreJob> jobTable() const;
    // The record of the unfinished job at `index` of m_jobs.
    StoreJob recordAt(int index) const;

    QList<Job> m_jobs; // the first runs
    QList<StoreJob> m_finishedJobs;
    QHash<QString, uint> m_installed; // manifest id -> build
    QHash<QString, uint> m_previous;  // manifest id -> the build an update replaced (RUY-1245)
    QString m_previousVersion;        // its version text, "" for the fixtures' rule
    QSet<QString> m_corrupt;
    QSet<QString> m_running; // manifest ids of the apps that run
    QTimer m_timer;
    int m_stepMs = 100;
    std::function<void()> m_answerAsAJobEnds;
    int m_jobCounter = 0;
    bool m_mounted = true;
    bool m_developerMode = false;
    bool m_paused = false;
    bool m_failNext = false;
    int m_pauseAt = 0;
};
