#pragma once

#include "UpdateBackend.h"

#include <QElapsedTimer>
#include <QObject>
#include <QQmlEngine>

#include <memory>

// QML face of org.ruyaos.Update1: the OS image version, the channel, an update that was found
// or is being staged (with its download job: bytes, rate, pause, resume, cancel), and the
// rollback. Backend: RUYA_SERVICES picks it (ServicesChoice.h).
class Update : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // idle | checking | downloading | staged | up-to-date | failed
    Q_PROPERTY(QString state READ state NOTIFY statusChanged)
    Q_PROPERTY(QString current READ current NOTIFY statusChanged)
    Q_PROPERTY(QString available READ available NOTIFY statusChanged)
    Q_PROPERTY(QString staged READ staged NOTIFY statusChanged)
    Q_PROPERTY(QString channel READ channel NOTIFY statusChanged)
    // "Restart automatically for updates": the service restarts into a staged image when the
    // console has been idle at night.
    Q_PROPERTY(bool autoRestart READ autoRestart NOTIFY statusChanged)
    // Unix seconds of the last finished check, 0 = never.
    Q_PROPERTY(qint64 lastCheck READ lastCheck NOTIFY statusChanged)
    // True while the service has announced an automatic restart (about two minutes ahead): the
    // shell tells the user, and any input calls it off. restartAt: unix seconds, 0 = none.
    Q_PROPERTY(bool restartPending READ restartPending NOTIFY restartPendingChanged)
    Q_PROPERTY(qint64 restartAt READ restartAt NOTIFY statusChanged)
    Q_PROPERTY(int progress READ progress NOTIFY statusChanged)
    Q_PROPERTY(bool rollbackAvailable READ rollbackAvailable NOTIFY statusChanged)
    Q_PROPERTY(QString error READ error NOTIFY statusChanged)
    // The image job (Update1's Job record, ADR-026 v2: id, source "update", state, phase,
    // percent, bytes_done, bytes_total, rate_bps, eta_s, resumable, ...); {} when there has been
    // none since the service started. For the Downloads page (RUY-30).
    Q_PROPERTY(QVariantMap job READ job NOTIFY jobChanged)
    // True once the service has answered (always, for the mock).
    Q_PROPERTY(bool ready READ isReady NOTIFY statusChanged)
    // Whether `job` is what the service says: true when the newest word on it arrived (a read of it, or its signal);
    // false before the first answer, while a read is open, after a failed one and when the service is lost (`job` is
    // empty then). `ready` never turns false again.
    Q_PROPERTY(bool known READ isKnown NOTIFY knownChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Update(std::unique_ptr<UpdateBackend> backend, QObject *parent = nullptr);
    ~Update() override;

    static Update *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QString state() const { return m_status.state; }
    QString current() const { return m_status.current; }
    QString available() const { return m_status.available; }
    QString staged() const { return m_status.staged; }
    QString channel() const { return m_status.channel; }
    bool autoRestart() const { return m_status.autoRestart; }
    qint64 lastCheck() const { return m_status.lastCheck; }
    qint64 restartAt() const { return m_status.restartAt; }
    bool restartPending() const { return m_status.restartAt > 0; }
    int progress() const { return m_status.progress; }
    bool rollbackAvailable() const { return m_status.rollbackAvailable; }
    QString error() const { return m_status.error; }
    QVariantMap job() const { return m_job; }
    bool isReady() const { return m_ready; }
    bool isKnown() const { return m_backend->jobKnown(); }
    bool isMock() const { return m_backend->isMock(); }

    // Reads the image job again (GetDownloadJob); `known` says when it is answered.
    Q_INVOKABLE void refreshJob();
    // Results arrive with requestFinished; the state changes arrive with statusChanged.
    Q_INVOKABLE void check();
    Q_INVOKABLE void download();
    // The download keeps its fetched layers; resume goes on from them; cancel stops it for good.
    Q_INVOKABLE void pauseDownload();
    Q_INVOKABLE void resumeDownload();
    Q_INVOKABLE void cancelDownload();
    Q_INVOKABLE void rollback();
    Q_INVOKABLE void setChannel(const QString &channel);
    Q_INVOKABLE void setAutoRestart(bool enabled);
    // Input arrived, or the first app started or the last one closed. Tells the service (so it
    // can tell idle from busy) at most once a minute, but a change of appRunning at once, and
    // every time while a restart is announced (the press that calls it off must get through).
    Q_INVOKABLE void noteActivity(bool appRunning);

    // Tests only, and only with the mock backend (otherwise a no-op / 0).
    Q_INVOKABLE void mockReset();
    // A status request whose reply (a snapshot of now) arrives after ms, and how many replies are
    // still due.
    Q_INVOKABLE void mockRefreshDelayed(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // A read of the image job whose answer comes after ms, one that fails, and the service going (a running download is
    // cut off: it comes back paused) and coming back.
    Q_INVOKABLE void mockRefreshJobDelayed(int ms);
    Q_INVOKABLE void mockRefreshJobFailing();
    Q_INVOKABLE void mockServiceLost();
    Q_INVOKABLE void mockServiceRegained();
    Q_INVOKABLE void mockSetUpdateExists(bool exists);
    Q_INVOKABLE void mockSetRollbackAvailable(bool available);
    Q_INVOKABLE void mockFailNextCheck();
    // The mock's download stands still at this percent (a test hold, not PauseDownload).
    Q_INVOKABLE void mockPauseDownloadAt(int percent);
    Q_INVOKABLE void mockResumeDownload();
    Q_INVOKABLE int mockRollbackCount() const;
    Q_INVOKABLE int mockActivityCount() const;
    Q_INVOKABLE bool mockLastActivityAppRunning() const;
    // The service announces an automatic restart at this unix time (0: calls it off).
    Q_INVOKABLE void mockAnnounceRestart(qint64 restartAt);
    Q_INVOKABLE void mockSetCallerIsAdmin(bool admin);

signals:
    void statusChanged();
    void jobChanged();
    void knownChanged();
    // restartPending changed: show or remove the notice.
    void restartPendingChanged();
    // method: "check" | "download" | "pauseDownload" | "resumeDownload" | "cancelDownload" |
    // "rollback" | "setChannel" | "setAutoRestart"; status: see the XML header.
    void requestFinished(const QString &method, const QString &status);
    // The state became "staged" (from another state): a restart finishes the update.
    void stagedReady(const QString &version);

private:
    void setJob(const QVariantMap &job);

    std::unique_ptr<UpdateBackend> m_backend;
    UpdateStatus m_status;
    QVariantMap m_job;
    bool m_ready = false;
    QElapsedTimer m_lastReport;
    bool m_lastAppRunning = false;
};
