#include "GameData.h"
#include "ServicesChoice.h"

#include "DBusGameDataBackend.h"
#include "GameDataEntry.h"
#include "MockGameDataBackend.h"
#include "Profiles.h"

namespace {
// Records as QML reads them (a list of maps).
QVariantList records(const QList<QVariantMap> &list)
{
    QVariantList out;
    for (const QVariantMap &record : list)
        out.append(record);
    return out;
}
} // namespace

GameData::GameData(std::unique_ptr<GameDataBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &GameDataBackend::deleteFinished, this, &GameData::deleteFinished);
    connect(m_backend.get(), &GameDataBackend::countFinished, this, &GameData::countFinished);
    connect(m_backend.get(), &GameDataBackend::entriesFinished, this,
            [this](quint64 call, const QString &status, const QList<QVariantMap> &records) {
        QVariantList entries;
        for (const QVariantMap &record : records)
            entries.append(gameDataEntry(record));
        emit entriesFinished(call, status, entries);
    });
    connect(m_backend.get(), &GameDataBackend::systemCountsFinished, this,
            [this](quint64 call, const QString &status, const QList<QVariantMap> &systems) {
        emit systemCountsFinished(call, status, records(systems));
    });
    connect(m_backend.get(), &GameDataBackend::previewScanFinished, this, &GameData::previewScanFinished);
    connect(m_backend.get(), &GameDataBackend::previewResultFinished, this,
            [this](quint64 call, const QString &status, const QVariantMap &result, const QList<QVariantMap> &systems,
                   const QList<QVariantMap> &incomplete, const QList<QVariantMap> &problems) {
        emit previewResultFinished(call, status, result, records(systems), records(incomplete), records(problems));
    });
    connect(m_backend.get(), &GameDataBackend::cancelPreviewFinished, this, &GameData::cancelPreviewFinished);
    connect(m_backend.get(), &GameDataBackend::scanFinished, this, &GameData::scanFinished);
    connect(m_backend.get(), &GameDataBackend::importFinished, this, &GameData::importFinished);
    connect(m_backend.get(), &GameDataBackend::jobProblemsFinished, this,
            [this](quint64 call, const QString &status, const QList<QVariantMap> &problems) {
        emit jobProblemsFinished(call, status, records(problems));
    });
    connect(m_backend.get(), &GameDataBackend::cancelJobFinished, this, &GameData::cancelJobFinished);
    connect(m_backend.get(), &GameDataBackend::locationsFinished, this,
            [this](quint64 call, const QString &status, const QList<QVariantMap> &locations) {
        emit locationsFinished(call, status, records(locations));
    });
    connect(m_backend.get(), &GameDataBackend::locationDrivesFinished, this,
            [this](quint64 call, const QString &status, const QList<QVariantMap> &drives) {
        emit locationDrivesFinished(call, status, records(drives));
    });
    connect(m_backend.get(), &GameDataBackend::addLocationFinished, this, &GameData::addLocationFinished);
    connect(m_backend.get(), &GameDataBackend::countMoveFinished, this, &GameData::countMoveFinished);
    connect(m_backend.get(), &GameDataBackend::moveFinished, this, &GameData::moveFinished);
    connect(m_backend.get(), &GameDataBackend::removeLocationFinished, this, &GameData::removeLocationFinished);
    connect(m_backend.get(), &GameDataBackend::locationsChanged, this, &GameData::locationsChanged);
    connect(m_backend.get(), &GameDataBackend::entriesChanged, this, &GameData::entriesChanged);
    connect(m_backend.get(), &GameDataBackend::entriesMayBeGone, this, &GameData::entriesMayBeGone);
    connect(m_backend.get(), &GameDataBackend::jobsListed, this, &GameData::onJobsListed);
    connect(m_backend.get(), &GameDataBackend::jobChanged, this, [this](const GameDataJob &job) {
        m_book.changed(job);
        rebuildJobs();
    });
    connect(m_backend.get(), &GameDataBackend::importAvailableFinished, this,
            [this](quint64 call, const QString &status, bool available) {
        // A reply that ImportAvailableChanged overtook is older than what the signal said.
        if (call != m_availableCall)
            return;
        m_availableCall = 0;
        if (status == QLatin1String("ok"))
            setImportAvailable(available);
    });
    connect(m_backend.get(), &GameDataBackend::serviceLost, this, [this] {
        m_book.lose();
        announceKnown();
        rebuildJobs();
        emit serviceLost();
    });
    // A new owner of the name: what the old one said may be stale (a running job it left is now
    // "interrupted", with no JobChanged), so both reads are made again.
    connect(m_backend.get(), &GameDataBackend::serviceStarted, this, [this] {
        refreshJobs();
        readImportAvailable();
        emit locationsChanged();
        emit entriesMayBeGone();
    });
    connect(m_backend.get(), &GameDataBackend::importAvailableChanged, this, [this](bool available) {
        m_availableCall = 0;
        setImportAvailable(available);
    });
}

GameData::~GameData() = default;

GameData *GameData::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<GameDataBackend> backend;
    if (ruya::useMockServices())
        backend = std::make_unique<MockGameDataBackend>();
    else
        backend = std::make_unique<DBusGameDataBackend>();
    auto *gameData = new GameData(std::move(backend));
    gameData->m_engine = qmlEngine;
    // `mine` is computed against the active profile: a switch recomputes it.
    if (auto *profiles = gameData->profiles())
        connect(profiles, &Profiles::activeProfileChanged, gameData, &GameData::rebuildJobs);
    // Two reads for the whole life of the singleton; the signals keep both current.
    gameData->refreshJobs();
    gameData->readImportAvailable();
    return gameData;
}

void GameData::readImportAvailable()
{
    m_availableCall = ++m_calls;
    m_backend->importAvailable(m_availableCall);
}

Profiles *GameData::profiles() const
{
    return m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
}

QString GameData::activeProfile() const
{
    auto *p = profiles();
    return p ? p->activeProfile() : QString();
}

void GameData::rebuildJobs()
{
    const QString profile = activeProfile();
    QVariantList view;
    for (const GameDataJob &job : m_book.jobs())
        view.append(gameDataJobRecord(job, profile));
    if (view == m_jobsView)
        return;             // every press of Guide reads the list again
    m_jobsView = view;
    emit jobsChanged();
}

void GameData::onJobsListed(quint64 call, const QString &status, const QList<GameDataJob> &jobs)
{
    const auto request = m_listRequests.constFind(call);
    if (request == m_listRequests.cend())
        return;
    const quint64 bookRequest = request.value();
    m_listRequests.erase(request);
    if (status != QLatin1String("ok")) {
        m_book.listFailed(bookRequest);
    } else if (m_book.listAnswered(bookRequest, jobs)) {
        rebuildJobs();
    }
    announceKnown();
    emit refreshJobsFinished(call, status);
}

void GameData::announceKnown()
{
    if (m_book.takeKnownChange())
        emit knownChanged();
}

void GameData::setImportAvailable(bool available)
{
    if (m_importAvailable == available)
        return;
    m_importAvailable = available;
    emit importAvailableChanged();
}

quint64 GameData::deleteEntries(const QStringList &ids)
{
    const quint64 call = ++m_calls;
    m_backend->deleteEntries(call, ids);
    return call;
}

quint64 GameData::countEntries(const QVariantMap &filter)
{
    const quint64 call = ++m_calls;
    m_backend->countEntries(call, filter);
    return call;
}

quint64 GameData::listEntries(const QVariantMap &filter, int offset, int limit)
{
    const quint64 call = ++m_calls;
    m_backend->listEntries(call, filter, quint32(qMax(0, offset)), quint32(qMax(0, limit)));
    return call;
}

quint64 GameData::listManagedEntries(const QVariantMap &filter, int offset, int limit)
{
    const quint64 call = ++m_calls;
    m_backend->listManagedEntries(call, filter, quint32(qMax(0, offset)), quint32(qMax(0, limit)));
    return call;
}

quint64 GameData::systemCounts()
{
    const quint64 call = ++m_calls;
    m_backend->systemCounts(call);
    return call;
}

quint64 GameData::previewScan(const QString &volume)
{
    const quint64 call = ++m_calls;
    m_backend->previewScan(call, volume);
    return call;
}

quint64 GameData::previewResult(const QString &scan)
{
    const quint64 call = ++m_calls;
    m_backend->previewResult(call, scan);
    return call;
}

quint64 GameData::cancelPreview(const QString &scan)
{
    const quint64 call = ++m_calls;
    m_backend->cancelPreview(call, scan);
    return call;
}

quint64 GameData::importVolume(const QString &volume, const QString &owner, const QString &scan,
                               const QStringList &systems)
{
    const quint64 call = ++m_calls;
    m_backend->importVolume(call, volume, owner, scan, systems);
    return call;
}

quint64 GameData::refreshJobs()
{
    const quint64 call = ++m_calls;
    m_listRequests.insert(call, m_book.listSent());
    announceKnown();
    m_backend->listJobs(call);
    return call;
}

quint64 GameData::jobProblems(const QString &job)
{
    const quint64 call = ++m_calls;
    m_backend->jobProblems(call, job);
    return call;
}

quint64 GameData::cancelJob(const QString &job)
{
    const quint64 call = ++m_calls;
    auto *p = profiles();
    const bool admin = p && p->active().value(QStringLiteral("role")).toString() == QLatin1String("admin");
    m_backend->cancelJob(call, job, activeProfile(), admin);
    return call;
}

quint64 GameData::listLocations()
{
    const quint64 call = ++m_calls;
    m_backend->listLocations(call);
    return call;
}

quint64 GameData::locationDrives()
{
    const quint64 call = ++m_calls;
    m_backend->locationDrives(call);
    return call;
}

quint64 GameData::addLocation(const QString &volume)
{
    const quint64 call = ++m_calls;
    m_backend->addLocation(call, volume, activeProfile());
    return call;
}

quint64 GameData::removeLocation(const QString &location)
{
    const quint64 call = ++m_calls;
    m_backend->removeLocation(call, location);
    return call;
}

quint64 GameData::countMove(const QVariantMap &filter, const QString &location)
{
    const quint64 call = ++m_calls;
    m_backend->countMove(call, filter, location);
    return call;
}

quint64 GameData::move(const QVariantMap &filter, const QString &location)
{
    const quint64 call = ++m_calls;
    m_backend->move(call, filter, location, activeProfile());
    return call;
}

QVariantMap GameData::job(const QString &id) const
{
    const GameDataJob *job = id.isEmpty() ? nullptr : m_book.find(id);
    return job ? gameDataJobRecord(*job, activeProfile()) : QVariantMap();
}

void GameData::mockReset()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get())) {
        mock->reset();
        m_book.clear();
        m_importAvailable = false;
        rebuildJobs();
        emit importAvailableChanged();
    }
}

void GameData::mockSetScan(const QVariantMap &scan)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setScan(scan);
}

void GameData::mockHoldScan(bool hold)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->holdScan(hold);
}

void GameData::mockFinishScan()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->finishScan();
}

void GameData::mockSignalScanFinished(const QString &scan)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        emit mock->scanFinished(scan);
}

void GameData::mockUnplug(const QString &volume)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->unplug(volume);
}

void GameData::mockSetDrives(const QVariantMap &drives)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setDrives(drives);
}

void GameData::mockSwapDrive(const QString &volume)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->swapDrive(volume);
}

void GameData::mockSetDriveFacts(const QString &volume, const QVariantMap &facts)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setDriveFacts(volume, facts);
}

void GameData::mockSetCheck(const QVariantMap &check)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setCheck(check);
}

void GameData::mockSetOpen(const QStringList &ids)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setOpen(ids);
}

void GameData::mockFillDuringMove(double bytes)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->fillDuringMove(quint64(bytes));
}

void GameData::mockSetMove(const QVariantMap &move)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setMove(move);
}

void GameData::mockSetFree(double bytes)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setFree(quint64(qMax(0.0, bytes)));
}

void GameData::mockSetImportAvailable(bool available)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setImportAvailable(available);
}

void GameData::mockJobFailure(const QString &reason)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setJobFailure(reason);
}

void GameData::mockHoldJob(bool hold)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->holdJob(hold);
}

void GameData::mockStepJob()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->stepJob();
}

void GameData::mockRestart()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->restart();
}

void GameData::mockEntriesChanged(const QStringList &added, const QStringList &removed, const QStringList &changed,
                                  const QStringList &behind)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->heardEntriesChanged(added, removed, changed, behind);
}

void GameData::mockServiceLost()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->loseService();
}

void GameData::mockServiceRegained()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        emit mock->serviceStarted();
}

void GameData::mockJobOvertakes(bool overtakes)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setJobOvertakes(overtakes);
}

void GameData::mockFault(const QString &status)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setFault(status);
}

void GameData::mockReplyDelay(int ms)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setReplyDelay(ms);
}

int GameData::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}

void GameData::mockSetEntries(const QVariantMap &entries)
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    if (!mock)
        return;
    QMap<QString, quint64> list;
    for (auto it = entries.cbegin(); it != entries.cend(); ++it)
        list.insert(it.key(), it.value().toULongLong());
    mock->setEntries(list);
}

void GameData::mockAddNeedsSystem(const QStringList &ids)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->addNeedsSystem(ids);
}

void GameData::mockAddCopy(const QString &id, const QString &of, bool dropped)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->addCopy(id, of, dropped);
}

QVariantMap GameData::mockEntries() const
{
    QVariantMap out;
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get())) {
        const auto entries = mock->entries();
        for (auto it = entries.cbegin(); it != entries.cend(); ++it)
            out.insert(it.key(), it.value());
    }
    return out;
}

QVariantList GameData::mockCalls() const
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    return mock ? mock->calls() : QVariantList();
}
