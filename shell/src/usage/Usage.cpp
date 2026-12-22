#include "Usage.h"
#include "ServicesChoice.h"

#include "DBusUsageBackend.h"
#include "MockUsageBackend.h"
#include "Profiles.h"
#include "Session.h"
#include "UsageStats.h"

#include <QDateTime>

#include <utility>

Usage::Usage(std::unique_ptr<UsageBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &UsageBackend::loaded, this, &Usage::onLoaded);
    connect(m_backend.get(), &UsageBackend::clearFinished, this, [this](const QString &profile, const QString &status) {
        if (profile != activeProfile())
            return;
        emit clearFinished(status);
        if (status == QLatin1String("ok")) {
            refresh();
            m_lastPlayed.clear();
            m_justEnded.clear();
            setLastPlayedHeld(std::nullopt);
            emit lastPlayedChanged();
            readLastPlayed(Show::AtOnce);
        }
    });
    connect(m_backend.get(), &UsageBackend::lastPlayedRead, this, &Usage::onLastPlayedRead);
    connect(m_backend.get(), &UsageBackend::serviceAppeared, this, [this] { readLastPlayed(Show::Quietly); });
    m_lastPlayedWait.setSingleShot(true);
    m_lastPlayedWait.setInterval(kLastPlayedWaitMs);
    connect(&m_lastPlayedWait, &QTimer::timeout, this, [this] {
        m_lastPlayedOf = activeProfile();
        emit lastPlayedChanged();
    });
    connect(m_backend.get(), &UsageBackend::usageChanged, this, [this](const QString &profile) {
        // Not while no Activity page is shown: the page reads the ledger when it opens (RUY-48).
        if (!profile.isEmpty() && profile == activeProfile() && !m_watchers.isEmpty())
            refresh();
    });
}

Usage::~Usage() = default;

Usage *Usage::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<UsageBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock)
        backend = std::make_unique<MockUsageBackend>();
    else
        backend = std::make_unique<DBusUsageBackend>();
    auto *usage = new Usage(std::move(backend));
    usage->m_engine = qmlEngine;
    // The ledger belongs to one profile: when another signs in, nothing of the old one stays.
    if (auto *profiles = qmlEngine ? qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr) {
        connect(profiles, &Profiles::activeProfileChanged, usage, &Usage::onProfileChanged);
        usage->onProfileChanged();      // somebody may be signed in already
    }
    if (auto *session = qmlEngine ? qmlEngine->singletonInstance<Session *>("RuyaShell", "Session") : nullptr) {
        connect(session, &Session::appExited, usage,
                [usage](const QString &instance, const QString &, int, const QString &reason) {
                    usage->onAppExited(instance, reason);
                });
    }
    return usage;
}

QString Usage::activeProfile() const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    return profiles ? profiles->activeProfile() : QString();
}

void Usage::onProfileChanged()
{
    forget();
    if (!m_watchers.isEmpty())
        refresh();
    m_lastPlayedOf.clear();
    m_lastPlayed.clear();
    m_justEnded.clear();
    m_lastPlayedKnown = false;
    m_lastPlayedFailed = false;
    setLastPlayedHeld(std::nullopt);
    m_lastPlayedWait.stop();
    emit lastPlayedChanged();
    if (activeProfile().isEmpty())
        return;
    m_lastPlayedWait.start();
    readLastPlayed(Show::Quietly);
}

bool Usage::awaitsLastPlayed(const QString &profile) const
{
    return !profile.isEmpty() && profile == activeProfile() && profile != m_lastPlayedOf;
}

qint64 Usage::lastPlayed(const QString &profile, const QString &item) const
{
    if (profile.isEmpty() || profile != m_lastPlayedOf)
        return 0;
    return qMax(m_lastPlayed.value(item), m_justEnded.value(item));
}

void Usage::readLastPlayed(Show show)
{
    const QString profile = activeProfile();
    if (profile.isEmpty())
        return;
    m_show = show;
    m_lastPlayedFailed = false;
    setLastPlayedHeld(std::nullopt);     // from before what this read is for
    m_backend->readLastPlayed(profile);
}

void Usage::onLastPlayedRead(const QString &profile, const QString &status, const QHash<QString, qint64> &times)
{
    if (profile != activeProfile())
        return;
    m_lastPlayedFailed = status != QLatin1String("ok");
    const bool waiting = m_lastPlayedOf != profile;
    m_lastPlayedWait.stop();
    m_lastPlayedOf = profile;
    if (!m_lastPlayedFailed) {
        setLastPlayedHeld(times);
        if (waiting || m_lastPlayedKnown || m_show == Show::AtOnce)
            takeLastPlayed();
    } else if (waiting) {
        emit lastPlayedChanged();
    }
}

void Usage::setLastPlayedHeld(const std::optional<QHash<QString, qint64>> &times)
{
    const bool was = m_lastPlayedHeld.has_value();
    m_lastPlayedHeld = times;
    if (was != times.has_value())
        emit lastPlayedHeldChanged();
}

void Usage::takeLastPlayed()
{
    if (!m_lastPlayedHeld)
        return;
    m_lastPlayed = *m_lastPlayedHeld;
    m_lastPlayedKnown = true;
    m_justEnded.clear();
    setLastPlayedHeld(std::nullopt);
    emit lastPlayedChanged();
}

// The service has the session in its record before it sends AppExited, but its answer comes later than the list without the
// app: the item keeps its place in between.
void Usage::onAppExited(const QString &instance, const QString &reason)
{
    const QString profile = activeProfile();
    const auto *session = m_engine->singletonInstance<Session *>("RuyaShell", "Session");
    const QVariantList running = session->running();
    for (const QVariant &v : running) {
        const QVariantMap run = v.toMap();
        if (run.value(QStringLiteral("instance")).toString() != instance)
            continue;
        if (run.value(QStringLiteral("profile")).toString() != profile)
            return;
        if (reason != QLatin1String("launch-failed")) {
            m_justEnded.insert(run.value(QStringLiteral("item")).toString(), QDateTime::currentSecsSinceEpoch());
            emit lastPlayedChanged();
        }
        break;
    }
    readLastPlayed(Show::AtOnce);
}

void Usage::forget()
{
    const bool wasReady = m_ready;
    m_ready = false;
    m_status.clear();
    m_today.clear();
    m_rows.clear();
    m_sessions.clear();
    m_week = UsageStats::week({}, {});
    m_top.clear();
    m_history.clear();
    m_highlights = UsageStats::highlights({}, {});
    m_pages = 1;
    m_pageRequested = false;
    m_more = false;
    m_capped = false;
    emit dataChanged();
    if (wasReady)
        emit readyChanged();
}

void Usage::refresh()
{
    const QString profile = activeProfile();
    if (profile.isEmpty()) {
        forget();
        return;
    }
    m_backend->refresh(profile, qMin(m_pages * kPageSize, kMaxSessions));
}

void Usage::setWatching(QObject *page, bool on)
{
    if (!page)
        return;
    if (!on) {
        m_watchers.remove(page);
        return;
    }
    if (m_watchers.contains(page))
        return;
    m_watchers.insert(page);
    if (!m_known.contains(page)) {                 // connect once, not on every show
        m_known.insert(page);
        connect(page, &QObject::destroyed, this, [this](QObject *gone) {
            m_watchers.remove(gone);
            m_known.remove(gone);
        });
    }
    refresh();
}

void Usage::loadMore()
{
    // One page at a time: a second call before the reply would skip a page (RUY-48).
    if (!m_more || m_pageRequested)
        return;
    m_pageRequested = true;
    ++m_pages;
    refresh();
}

void Usage::onLoaded(const QString &profile, const UsageSnapshot &snapshot)
{
    // A reply for a profile that is no longer active is dropped: its data must not show.
    if (profile != activeProfile())
        return;
    m_pageRequested = false;
    const bool wasReady = m_ready;
    const QString oldStatus = m_status;
    m_status = snapshot.status;
    m_ready = snapshot.status == QLatin1String("ok");
    if (m_ready) {
        // Fewer sessions than asked for: that was all of them. Asking for the most the service lists: the rest is out of reach.
        const bool full = snapshot.sessions.size() >= snapshot.limit;
        const bool more = full && snapshot.limit < kMaxSessions;
        const bool capped = full && snapshot.limit >= kMaxSessions;
        const bool same = m_today == snapshot.today && m_rows == snapshot.rows && m_sessions == snapshot.sessions
                          && m_more == more && m_capped == capped;
        if (!same) {
            m_more = more;
            m_capped = capped;
            m_today = snapshot.today;
            m_rows = snapshot.rows;
            m_sessions = snapshot.sessions;
            m_week = UsageStats::week(m_rows, m_today);
            m_top = UsageStats::top(m_rows, m_today);
            m_history = UsageStats::history(m_sessions, kMaxSessions);
            m_highlights = UsageStats::highlights(m_rows, m_today);
            emit dataChanged();
        }
    }
    if (wasReady != m_ready || oldStatus != m_status)
        emit readyChanged();
}

QVariantMap Usage::game(const QString &appId) const
{
    return UsageStats::game(m_rows, appId, m_today);
}

int Usage::daysAgo(const QString &day) const
{
    return UsageStats::daysAgo(day, m_today);
}

void Usage::clearHistory()
{
    const QString profile = activeProfile();
    if (profile.isEmpty()) {
        emit clearFinished(QStringLiteral("not-allowed"));
        return;
    }
    m_backend->clearHistory(profile);
}

void Usage::reportPresence(const QString &instance, const QString &attention)
{
    m_backend->reportPresence(activeProfile(), instance, attention);
    if (std::exchange(m_presence, {instance, attention}) == qMakePair(instance, attention))
        return;
    if (m_lastPlayedHeld)
        takeLastPlayed();
    else if (m_lastPlayedFailed)
        readLastPlayed(Show::AtOnce);
}

void Usage::mockReset()
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get())) {
        mock->reset();
        forget();
    }
}

void Usage::mockSetData(const QString &profile, const QVariantList &sessions, const QString &today)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get())) {
        mock->setToday(today);
        mock->setData(profile, sessions);
    }
}

void Usage::mockSeedDemo(const QString &profile, const QString &today)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->seedDemo(profile, today);
}

void Usage::mockSetPlayRecord(const QHash<QString, qint64> &times)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get())) {
        mock->setPlayRecord(times);
        readLastPlayed(Show::AtOnce);
    }
}

void Usage::mockSetLastPlayed(const QString &profile, const QVariantMap &times)
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    if (!mock)
        return;
    QHash<QString, qint64> record;
    for (auto it = times.cbegin(); it != times.cend(); ++it)
        record.insert(it.key(), it.value().toLongLong());
    mock->setLastPlayed(profile, record);
}

void Usage::mockHoldLastPlayed(bool hold)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->holdLastPlayed(hold);
}

void Usage::mockLastPlayedDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get())) {
        mock->delayNextLastPlayed(ms);
        readLastPlayed(Show::AtOnce);
    }
}

void Usage::mockFailLastPlayed(bool fail)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->failLastPlayed(fail);
}

int Usage::mockLastPlayedReads() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->lastPlayedReads() : 0;
}

void Usage::mockRefreshDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->setReplyDelay(ms);
}

void Usage::mockFailNextClear(const QString &status)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->failNextClear(status);
}

void Usage::mockFailNextRefresh(const QString &status)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->failNextRefresh(status);
}

void Usage::mockTouch(const QString &profile)
{
    if (auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get()))
        mock->touch(profile);
}

int Usage::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}

QVariantMap Usage::mockLastPresence() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->lastPresence() : QVariantMap();
}

int Usage::mockReadCount() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->readCount() : 0;
}

int Usage::mockLastLimit() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->lastLimit() : 0;
}

int Usage::mockPresenceCount() const
{
    auto *mock = qobject_cast<MockUsageBackend *>(m_backend.get());
    return mock ? mock->presenceCount() : 0;
}
