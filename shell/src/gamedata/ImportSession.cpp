#include "ImportSession.h"

#include "GameData.h"
#include "Profiles.h"
#include "Storage.h"

#include <utility>

ImportSession::ImportSession(GameData *gameData, Storage *storage, Profiles *profiles, QObject *parent)
    : QObject(parent)
    , m_gameData(gameData)
    , m_storage(storage)
    , m_profiles(profiles)
{
    if (m_gameData) {
        connect(m_gameData, &GameData::previewScanFinished, this, &ImportSession::onScanReply);
        connect(m_gameData, &GameData::previewResultFinished, this, &ImportSession::onResult);
        connect(m_gameData, &GameData::scanFinished, this, &ImportSession::onScanFinished);
        connect(m_gameData, &GameData::locationsFinished, this, &ImportSession::onLocations);
        connect(m_gameData, &GameData::importFinished, this, &ImportSession::onImported);
        connect(m_gameData, &GameData::serviceLost, this, &ImportSession::onServiceLost);
        connect(m_gameData, &GameData::jobsChanged, this, [this] {
            if (!m_jobId.isEmpty())
                emit jobChanged();
        });
    }
    if (m_storage)
        connect(m_storage, &Storage::volumesChanged, this, &ImportSession::onVolumes);
}

ImportSession *ImportSession::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    if (!qmlEngine)
        return new ImportSession(nullptr, nullptr, nullptr);
    return new ImportSession(qmlEngine->singletonInstance<GameData *>("RuyaShell", "GameData"),
                             qmlEngine->singletonInstance<Storage *>("RuyaShell", "Storage"),
                             qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles"));
}

qint64 ImportSession::sumOfChosen(const QString &key) const
{
    qint64 sum = 0;
    for (const QVariant &system : m_systems) {
        const QVariantMap group = system.toMap();
        if (m_selected.contains(group.value(QStringLiteral("system")).toString()))
            sum += group.value(key).toLongLong();
    }
    return sum;
}

qint64 ImportSession::toCopyBytes() const
{
    return sumOfChosen(QStringLiteral("bytes"));
}

int ImportSession::toCopyGames() const
{
    return int(sumOfChosen(QStringLiteral("games")));
}

qint64 ImportSession::neededBytes() const
{
    return sumOfChosen(QStringLiteral("room"));
}

int ImportSession::knownGames() const
{
    return int(sumOfChosen(QStringLiteral("duplicates")));
}

bool ImportSession::enoughSpace() const
{
    return m_free < 0 || neededBytes() <= m_free;
}

QVariantMap ImportSession::job() const
{
    return m_gameData && !m_jobId.isEmpty() ? m_gameData->job(m_jobId) : QVariantMap();
}

void ImportSession::start(const QString &volume)
{
    if (!m_gameData || volume.isEmpty())
        return;
    // A new Scan replaces the held one at the service: nothing to cancel first. Answers to the
    // calls before are no longer this session's (their numbers are forgotten).
    detachImport();
    m_state = QStringLiteral("scanning");
    m_volume = volume;
    m_scanId.clear();
    m_reason.clear();
    m_result.clear();
    m_systems.clear();
    m_incomplete.clear();
    m_problems.clear();
    m_selected.clear();
    m_free = -1;
    m_resultCall = 0;
    m_volumeSeen = volumePresent();
    m_scanCall = m_gameData->previewScan(volume);
    m_locationsCall = m_gameData->listLocations();
    emit changed();
}

void ImportSession::cancel()
{
    if (m_gameData && !m_scanId.isEmpty())
        m_gameData->cancelPreview(m_scanId);
    // A Scan still on its way is cancelled when its reply names it (onScanReply).
    detachImport();
    m_state = QStringLiteral("idle");
    m_volume.clear();
    m_scanId.clear();
    m_reason.clear();
    m_result.clear();
    m_systems.clear();
    m_incomplete.clear();
    m_problems.clear();
    m_selected.clear();
    m_free = -1;
    m_scanCall = 0;
    m_resultCall = 0;
    m_locationsCall = 0;
    m_volumeSeen = false;
    emit changed();
}

void ImportSession::toggle(const QString &system)
{
    if (m_state != QLatin1String("ready"))
        return;
    QStringList known;
    for (const QVariant &group : std::as_const(m_systems))
        known.append(group.toMap().value(QStringLiteral("system")).toString());
    if (!known.contains(system))
        return;
    QStringList selected;
    for (const QString &id : std::as_const(known)) {
        const bool on = id == system ? !m_selected.contains(id) : m_selected.contains(id);
        if (on)
            selected.append(id);
    }
    m_selected = selected;
    emit changed();
}

bool ImportSession::importNow(const QString &owner)
{
    if (!m_gameData || m_state != QLatin1String("ready") || m_importCall != 0 || m_selected.isEmpty())
        return false;
    // The owner is the signed-in profile, never empty, never a guest.
    if (owner.isEmpty() || !m_profiles || m_profiles->activeProfile() != owner || m_profiles->activeIsGuest())
        return false;
    m_importCall = m_gameData->importVolume(m_volume, owner, m_scanId, m_selected);
    return true;
}

void ImportSession::onScanReply(quint64 call, const QString &status, const QString &scan)
{
    if (call != m_scanCall) {
        // A scan this session no longer wants (cancelled or replaced before its reply): drop it,
        // unless a newer Scan already replaced it at the service (then this is a quiet not-found).
        if (call != 0 && status == QLatin1String("ok") && m_gameData && scan != m_scanId)
            m_gameData->cancelPreview(scan);
        return;
    }
    m_scanCall = 0;
    if (status == QLatin1String("ok")) {
        m_scanId = scan;
        // ScanFinished may have come before this reply and been ignored: ask once now.
        askResult();
        emit changed();
        return;
    }
    // "not-found" is the service's one answer for a drive that left and for one it refuses
    // (GameData1.Scan): a drive the console still lists did not leave.
    if (status == QLatin1String("not-found"))
        endNotHeld(QStringLiteral("unreadable"), status);
    else
        end(QStringLiteral("failed"), status);
}

void ImportSession::askResult()
{
    m_resultCall = m_gameData->previewResult(m_scanId);
}

void ImportSession::onScanFinished(const QString &scan)
{
    if (scan.isEmpty() || scan != m_scanId || m_state != QLatin1String("scanning"))
        return;
    askResult();
}

void ImportSession::onResult(quint64 call, const QString &status, const QVariantMap &result,
                             const QVariantList &systems, const QVariantList &incomplete,
                             const QVariantList &problems)
{
    if (call == 0 || call != m_resultCall)
        return;
    m_resultCall = 0;
    if (status == QLatin1String("not-found")) {
        endNotHeld(QStringLiteral("failed"), status);
        return;
    }
    if (status != QLatin1String("ok")) {
        end(QStringLiteral("failed"), status);
        return;
    }
    if (result.value(QStringLiteral("state")).toString() == QLatin1String("running"))
        return; // ScanFinished asks again
    const QString scanStatus = result.value(QStringLiteral("status")).toString();
    if (scanStatus == QLatin1String("cancelled")) {
        endNotHeld(QStringLiteral("failed"), scanStatus);
        return;
    }
    m_result = result;
    m_systems = systems;
    m_incomplete = incomplete;
    m_problems = problems;
    if (scanStatus == QLatin1String("ok")) {
        m_selected.clear();
        for (const QVariant &group : systems)
            m_selected.append(group.toMap().value(QStringLiteral("system")).toString());
        const uint games = result.value(QStringLiteral("games")).toUInt();
        const uint duplicates = result.value(QStringLiteral("duplicates")).toUInt();
        m_state = games > 0 ? QStringLiteral("ready")
                : duplicates > 0 ? QStringLiteral("allDuplicates")
                                 : QStringLiteral("empty");
        m_reason.clear();
        emit changed();
        return;
    }
    const QString why = result.value(QStringLiteral("reason")).toString();
    m_state = why == QLatin1String("drive-unreadable") ? QStringLiteral("unreadable") : QStringLiteral("failed");
    m_reason = why.isEmpty() ? scanStatus : why;
    emit changed();
}

void ImportSession::onLocations(quint64 call, const QString &status, const QVariantList &locations)
{
    if (call == 0 || call != m_locationsCall)
        return;
    m_locationsCall = 0;
    m_free = -1;
    if (status == QLatin1String("ok")) {
        // An import goes to "internal" (in-place locations are RUY-1420's).
        for (const QVariant &location : locations) {
            const QVariantMap record = location.toMap();
            if (record.value(QStringLiteral("id")).toString() == QLatin1String("internal"))
                m_free = record.value(QStringLiteral("free")).toLongLong();
        }
    }
    emit changed();
}

void ImportSession::detachImport()
{
    if (m_importCall != 0)
        m_detachedImports.append(std::exchange(m_importCall, 0));
}

void ImportSession::onServiceLost()
{
    // The service's scan went with it, without a ScanFinished: a session that waits for one, or
    // holds a result it could import, ends now (an empty or unreadable drive still reads true). An
    // Import on its way answers by itself.
    if (m_state == QLatin1String("scanning") || m_state == QLatin1String("ready"))
        end(QStringLiteral("failed"), QStringLiteral("restarted"));
}

void ImportSession::onImported(quint64 call, const QString &status, const QString &job)
{
    if (call != 0 && m_detachedImports.removeOne(call)) {
        // The answer of an Import whose scan the session left: the caller still hears it, the
        // state and the new scan stay as they are.
        emit finished(status, status == QLatin1String("ok") ? job : QString());
        return;
    }
    if (call == 0 || call != m_importCall)
        return;
    m_importCall = 0;
    // The scan is consumed whatever the answer: a retry is a new start().
    if (status == QLatin1String("ok")) {
        m_jobId = job;
        m_scanId.clear();
        m_state = QStringLiteral("idle");
        m_reason.clear();
        emit changed();
        emit jobChanged();
    } else if (status == QLatin1String("not-found")) {
        endNotHeld(QStringLiteral("failed"), status);
    } else {
        end(QStringLiteral("failed"), status);
    }
    emit finished(status, status == QLatin1String("ok") ? job : QString());
}

bool ImportSession::volumePresent() const
{
    if (!m_storage || m_volume.isEmpty())
        return false;
    for (const QVariant &volume : m_storage->volumes()) {
        const QVariantMap v = volume.toMap();
        if (v.value(QStringLiteral("id")).toString() == m_volume && v.value(QStringLiteral("removable")).toBool()
            && v.value(QStringLiteral("mounted")).toBool())
            return true;
    }
    return false;
}

void ImportSession::onVolumes()
{
    if (m_volume.isEmpty() || m_state == QLatin1String("idle") || m_state == QLatin1String("gone"))
        return;
    if (volumePresent()) {
        m_volumeSeen = true;
        return;
    }
    // A volume Storage listed and no longer does was unplugged: the service drops its scan (a
    // finished one silently), so the sheet says so now rather than at Import.
    if (m_volumeSeen)
        end(QStringLiteral("gone"));
}

void ImportSession::endNotHeld(const QString &listedState, const QString &reason)
{
    // Where the service hears of an unplug first, Storage's own word follows: onVolumes() then
    // turns this into "gone".
    if (volumePresent())
        end(listedState, reason);
    else
        end(QStringLiteral("gone"));
}

void ImportSession::end(const QString &state, const QString &reason)
{
    m_state = state;
    m_reason = state == QLatin1String("gone") ? QString() : reason;
    m_scanId.clear();
    m_scanCall = 0;
    m_resultCall = 0;
    emit changed();
}
