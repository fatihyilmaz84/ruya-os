#include "Play.h"
#include "ServicesChoice.h"

#include "DBusPlayBackend.h"
#include "MockPlayBackend.h"

#include <algorithm>
#include <utility>

Play::Play(std::unique_ptr<PlayBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &PlayBackend::sourcesListed, this, [this](const QList<PlaySource> &sources) {
        QVariantList list;
        for (const PlaySource &s : sources)
            list.append(s.toVariant());
        setAvailable(true);
        if (list != m_sources) {
            m_sources = list;
            emit sourcesChanged();
        }
    });
    connect(m_backend.get(), &PlayBackend::sourcesChanged, this, [this] { m_backend->listSources(); });
    connect(m_backend.get(), &PlayBackend::inspected, this, [this](const QString &path, const PlayInfo &info) {
        emit inspected(path, info.toVariant());
    });
    connect(m_backend.get(), &PlayBackend::previousRead, this, [this](const QString &appId, const PlayPrevious &previous) {
        emit previousRead(appId, previous.toVariant());
    });
    connect(m_backend.get(), &PlayBackend::developerModeChanged, this, [this](bool on) {
        if (m_developerMode == on)
            return;
        m_developerMode = on;
        emit developerModeChanged();
    });
    connect(m_backend.get(), &PlayBackend::answered, this,
            [this](const QString &op, const QString &key, const QString &status) {
        // A job is the caller's only once the service accepted it; a refused call (busy, forbidden, ...) is none.
        // Only the answer to the pending call itself settles it: an Inspect answered while an Install of the same
        // path waits (they share the key) leaves the Install pending.
        const auto pending = m_pending.constFind(key);
        if (pending != m_pending.cend() && pending.value() == op) {
            m_pending.erase(pending);
            if (status == QLatin1String("ok"))
                m_requested.insert(key, op);
            emit inFlightChanged();
        }
        emit answered(op, key, status);
    });
    connect(m_backend.get(), &PlayBackend::jobChanged, this, [this](const QString &key, const StoreJob &record) {
        if (record.state != QLatin1String("running"))
            return; // queued: shown once it runs
        m_lost.remove(key); // a job after the lost one: the lost one is history
        m_jobs.insert(key, QVariantMap{{QStringLiteral("percent"), int(record.percent)}, {QStringLiteral("phase"), record.phase}});
        emit jobsChanged();
    });
    connect(m_backend.get(), &PlayBackend::recordChanged, this, [this](const StoreJob &record) {
        m_queue.changed(record);
        emit queueChanged();
    });
    connect(m_backend.get(), &PlayBackend::jobsKnownChanged, this, &Play::knownChanged);
    connect(m_backend.get(), &PlayBackend::jobFinished, this, [this](const QString &key, const QString &status) {
        m_lost.remove(key);
        if (m_jobs.remove(key))
            emit jobsChanged();
        finishJob(key, status);
    });
    connect(m_backend.get(), &PlayBackend::serviceLost, this, [this](const QHash<QString, QString> &jobKeys) {
        setAvailable(false);
        // A job of the lost service never finishes; do not show it for ever. Pages waiting for its
        // result get "failed" so that they stop working.
        QStringList keys = m_jobs.keys();
        for (const QString &key : jobKeys) {
            if (!keys.contains(key))
                keys.append(key);
        }
        if (!m_jobs.isEmpty()) {
            m_jobs.clear();
            emit jobsChanged();
        }
        if (m_queue.clear())
            emit queueChanged();
        for (const QString &key : keys)
            m_lost.insert(key, jobKeys.key(key));
        for (const QString &key : keys)
            finishJob(key, QStringLiteral("failed"));
    });
    connect(m_backend.get(), &PlayBackend::jobsListed, this, [this](const QList<StoreJob> &jobs) {
        setAvailable(true);
        // The table is the truth: it replaces what was shown, which may be stale.
        m_queue.listed(jobs);
        emit queueChanged();
        QVariantMap running;
        m_listed.clear();
        for (const StoreJob &j : jobs) {
            m_listed.insert(j.appId, {j.kind, j.title});
            if (j.state == QLatin1String("running"))
                running.insert(j.appId, QVariantMap{{QStringLiteral("percent"), int(j.percent)}, {QStringLiteral("phase"), j.phase}});
        }
        if (running != m_jobs) {
            m_jobs = running;
            emit jobsChanged();
        }
        // A job given up as failed may have a different result: found by its job id, not by its key.
        const QHash<QString, QString> lost = std::exchange(m_lost, {});
        for (auto it = lost.cbegin(); it != lost.cend(); ++it) {
            if (it.value().isEmpty())
                continue;
            const auto job = std::find_if(jobs.cbegin(), jobs.cend(), [&it](const StoreJob &j) { return j.id == it.value(); });
            if (job != jobs.cend() && job->state == QLatin1String("finished") && job->status != QLatin1String("failed"))
                finishJob(it.key(), job->status);
        }
        emit jobsReconciled();
    });
    m_backend->listSources();
    m_backend->readDeveloperMode();
    m_backend->listJobs();
}

Play::~Play() = default;

Play *Play::create(QQmlEngine *, QJSEngine *)
{
    std::unique_ptr<PlayBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock)
        backend = std::make_unique<MockPlayBackend>();
    else
        backend = std::make_unique<DBusPlayBackend>();
    return new Play(std::move(backend));
}

void Play::setAvailable(bool available)
{
    if (m_available == available)
        return;
    m_available = available;
    emit availableChanged();
}

Play::JobInfo Play::infoOf(const QString &key) const
{
    JobInfo info = m_listed.value(key);
    const auto asked = m_requested.constFind(key);
    if (asked != m_requested.cend())
        info.kind = asked.value();
    return info;
}

void Play::finishJob(const QString &key, const QString &status)
{
    const JobInfo info = infoOf(key);
    if (m_requested.remove(key))
        emit inFlightChanged();
    m_listed.remove(key);
    emit jobFinished(key, status, info.kind, info.name);
}

void Play::inspect(const QString &path)
{
    m_backend->inspect(path);
}

void Play::install(const QString &path, bool adminApproved)
{
    m_pending.insert(path, QStringLiteral("install"));
    emit inFlightChanged();
    m_backend->install(path, adminApproved);
}

void Play::verify(const QString &appId)
{
    m_pending.insert(appId, QStringLiteral("verify"));
    emit inFlightChanged();
    m_backend->verify(appId);
}

void Play::remove(const QString &appId, bool adminApproved)
{
    m_pending.insert(appId, QStringLiteral("remove"));
    emit inFlightChanged();
    m_backend->remove(appId, adminApproved);
}

void Play::readPrevious(const QString &appId)
{
    m_backend->readPrevious(appId);
}

void Play::rollback(const QString &appId, bool adminApproved)
{
    m_pending.insert(appId, QStringLiteral("rollback"));
    emit inFlightChanged();
    m_backend->rollback(appId, adminApproved);
}

QStringList Play::inFlight() const
{
    QStringList keys = m_pending.keys();
    for (auto it = m_requested.cbegin(); it != m_requested.cend(); ++it) {
        if (!keys.contains(it.key()))
            keys.append(it.key());
    }
    keys.sort();
    return keys;
}

bool Play::isPlayApp(const QString &appId) const
{
    return appId.startsWith(QLatin1String("play.")) && appId.size() > 5;
}

void Play::cancel(const QString &key)
{
    m_backend->cancel(key);
}

void Play::setDeveloperMode(bool on, bool adminApproved)
{
    m_backend->requestDeveloperMode(on, adminApproved);
}

void Play::refreshSources()
{
    m_backend->listSources();
}

void Play::refreshJobs()
{
    m_backend->listJobs();
}

void Play::mockReset()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get())) {
        mock->reset();
        m_jobs.clear();
        m_lost.clear();
        m_pending.clear();
        m_requested.clear();
        m_listed.clear();
        emit jobsChanged();
        if (m_queue.clear())
            emit queueChanged();
        emit inFlightChanged();
        if (m_developerMode) {
            m_developerMode = false;
            emit developerModeChanged();
        }
        mock->listSources();
    }
}

void Play::mockSetDriveMounted(bool mounted)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->setDriveMounted(mounted);
}

void Play::mockSetDeveloperMode(bool on)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->setDeveloperMode(on);
}

void Play::mockSetInstalled(const QString &appId, uint build)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->setInstalled(appId, build);
}

void Play::mockSetPrevious(const QString &appId, uint build, const QString &version)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->setPrevious(appId, build, version);
}

void Play::mockSetRunning(const QString &appId, bool running)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->setRunning(appId, running);
}

void Play::mockCorruptInstalled(const QString &appId)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->corruptInstalled(appId);
}

void Play::mockPauseJobs(bool paused)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->pauseJobs(paused);
}

void Play::mockPauseAtPercent(int percent)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->pauseAtPercent(percent);
}

void Play::mockFailNext()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->failNext();
}

void Play::mockServiceLost()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->loseService();
}

void Play::mockServiceRegained()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->regainService();
}

void Play::mockListJobsDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->listJobsDelayed(ms);
}

void Play::mockListJobsAsAJobEnds()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->listJobsAsAJobEnds();
}

void Play::mockListJobsFailing()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get()))
        mock->listJobsFailing();
}

void Play::mockRestartShell()
{
    if (auto *mock = qobject_cast<MockPlayBackend *>(m_backend.get())) {
        m_pending.clear();
        m_requested.clear();
        emit inFlightChanged();
        m_listed.clear();
        m_lost.clear();
        if (!m_jobs.isEmpty()) {
            m_jobs.clear();
            emit jobsChanged();
        }
        if (m_queue.clear())
            emit queueChanged();
        mock->restartShell();
    }
}

QString Play::mockPath(const QString &fixture) const
{
    return MockPlayBackend::pathOf(fixture);
}
