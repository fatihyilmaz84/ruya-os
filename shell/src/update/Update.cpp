#include "Update.h"
#include "ServicesChoice.h"

#include "DBusUpdateBackend.h"
#include "MockUpdateBackend.h"

Update::Update(std::unique_ptr<UpdateBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &UpdateBackend::statusChanged, this, [this](const UpdateStatus &status) {
        const bool becameStaged = status.state == QLatin1String("staged") && m_status.state != status.state;
        const bool pendingChanged = (status.restartAt > 0) != (m_status.restartAt > 0);
        m_status = status;
        m_ready = true;
        emit statusChanged();
        if (pendingChanged)
            emit restartPendingChanged();
        if (becameStaged)
            emit stagedReady(status.staged);
    });
    connect(m_backend.get(), &UpdateBackend::jobChanged, this, &Update::setJob);
    connect(m_backend.get(), &UpdateBackend::jobKnownChanged, this, &Update::knownChanged);
    connect(m_backend.get(), &UpdateBackend::serviceLost, this, [this] {
        setJob({});
        // The check or download went with the service; what is staged or available stays.
        if (m_status.state == QLatin1String("checking") || m_status.state == QLatin1String("downloading")) {
            m_status.state = QStringLiteral("idle");
            emit statusChanged();
        }
    });
    connect(m_backend.get(), &UpdateBackend::requestFinished, this, &Update::requestFinished);
    m_backend->refresh();
}

Update::~Update() = default;

void Update::setJob(const QVariantMap &job)
{
    if (job == m_job)
        return;
    m_job = job;
    emit jobChanged();
}

void Update::refreshJob()
{
    m_backend->refreshJob();
}

Update *Update::create(QQmlEngine *, QJSEngine *)
{
    std::unique_ptr<UpdateBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock)
        backend = std::make_unique<MockUpdateBackend>();
    else
        backend = std::make_unique<DBusUpdateBackend>();
    return new Update(std::move(backend));
}

void Update::check()
{
    m_backend->check();
}

void Update::download()
{
    m_backend->download();
}

void Update::pauseDownload()
{
    m_backend->pauseDownload();
}

void Update::resumeDownload()
{
    m_backend->resumeDownload();
}

void Update::cancelDownload()
{
    m_backend->cancelDownload();
}

void Update::rollback()
{
    m_backend->rollback();
}

void Update::setChannel(const QString &channel)
{
    m_backend->setChannel(channel);
}

void Update::setAutoRestart(bool enabled)
{
    m_backend->setAutoRestart(enabled);
}

void Update::noteActivity(bool appRunning)
{
    // A minute is plenty for a 30-minute idle rule, and keeps a held stick off the bus. An app
    // starting is reported at once: nobody may touch the controller during a film, and the
    // service must not restart into an update under it. Closing the last app is reported at once too.
    // While a restart is announced every press is reported: it is the one that calls it off.
    constexpr qint64 ReportEveryMs = 60 * 1000;
    if (!restartPending() && m_lastReport.isValid() && m_lastReport.elapsed() < ReportEveryMs
        && appRunning == m_lastAppRunning)
        return;
    m_lastReport.start();
    m_lastAppRunning = appRunning;
    m_backend->reportActivity(appRunning);
}

void Update::mockRefreshDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->refreshDelayed(ms);
}

void Update::mockRefreshJobDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->refreshJobDelayed(ms);
}

void Update::mockRefreshJobFailing()
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->refreshJobFailing();
}

void Update::mockServiceLost()
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->loseService();
}

void Update::mockServiceRegained()
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->regainService();
}

int Update::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}

void Update::mockReset()
{
    m_lastReport.invalidate();
    m_lastAppRunning = false;
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->reset();
}

void Update::mockSetUpdateExists(bool exists)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->setUpdateExists(exists);
}

void Update::mockSetRollbackAvailable(bool available)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->setRollbackAvailable(available);
}

void Update::mockFailNextCheck()
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->setFailNext(true);
}

void Update::mockPauseDownloadAt(int percent)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->setPauseAt(percent);
}

void Update::mockResumeDownload()
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->resume();
}

void Update::mockSetCallerIsAdmin(bool admin)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->setCallerIsAdmin(admin);
}

void Update::mockAnnounceRestart(qint64 restartAt)
{
    if (auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get()))
        mock->announceRestart(restartAt);
}

int Update::mockRollbackCount() const
{
    auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get());
    return mock ? mock->rollbackCount() : 0;
}

int Update::mockActivityCount() const
{
    auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get());
    return mock ? mock->activityCount() : 0;
}

bool Update::mockLastActivityAppRunning() const
{
    auto *mock = qobject_cast<MockUpdateBackend *>(m_backend.get());
    return mock && mock->lastActivityAppRunning();
}
