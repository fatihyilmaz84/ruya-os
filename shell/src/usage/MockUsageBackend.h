#pragma once

#include "UsageBackend.h"

#include <QHash>
#include <QList>
#include <QSet>
#include <QVariantMap>

// In-memory ledger. Data is per profile: a list of sessions { appId, start (unix s), seconds,
// reason, day "YYYY-MM-DD" }; the day rows are computed from them the way the service does (one
// row per app and day; the session counts on its day). Without data a profile has an empty
// ledger and, as its last played times, the default play record (setPlayRecord: the mock Library's scenario, until a clear
// or setLastPlayed). `setData` fills it (tests), `seedDemo` makes weeks of plausible play relative to a
// date (screenshots, a development run).
class MockUsageBackend final : public UsageBackend
{
    Q_OBJECT

public:
    explicit MockUsageBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void refresh(const QString &profile, int limit) override;
    void readLastPlayed(const QString &profile) override;
    void clearHistory(const QString &profile) override;
    void reportPresence(const QString &profile, const QString &instance, const QString &attention) override;

    void setToday(const QString &today) { m_today = today; }
    void setData(const QString &profile, const QVariantList &sessions) { m_data.insert(profile, sessions); }
    void seedDemo(const QString &profile, const QString &today);
    void setReplyDelay(int ms) { m_delayMs = ms; }
    void failNextClear(const QString &status) { m_failClear = status; }
    void failNextRefresh(const QString &status) { m_failRefresh = status; }
    // The last played times every profile has besides its sessions, and those of one profile instead.
    void setPlayRecord(const QHash<QString, qint64> &times)
    {
        m_playRecord = times;
        m_ownRecords.clear();
    }
    void setLastPlayed(const QString &profile, const QHash<QString, qint64> &times) { m_ownRecords.insert(profile, times); }
    // From now on readLastPlayed gets no answer until this is ended (then the last one asked is answered), or answers "failed".
    void holdLastPlayed(bool hold);
    // The next readLastPlayed is answered `ms` later, with what is true when it was asked.
    void delayNextLastPlayed(int ms) { m_lastPlayedDelayMs = ms; }
    void failLastPlayed(bool fail) { m_failLastPlayed = fail; }
    int lastPlayedReads() const { return m_lastPlayedReads; }
    void touch(const QString &profile) { emit usageChanged(profile); }
    int pendingReplies() const { return m_pending; }
    int readCount() const { return m_reads; }
    int lastLimit() const { return m_lastLimit; }
    QVariantMap lastPresence() const { return m_presence; }
    int presenceCount() const { return m_presenceCount; }
    void reset();

private:
    UsageSnapshot snapshotOf(const QString &profile, int limit) const;
    QHash<QString, qint64> lastPlayedOf(const QString &profile) const;

    QHash<QString, QVariantList> m_data;
    QString m_today;
    int m_delayMs = 0;
    int m_pending = 0;
    int m_reads = 0;     // refresh() calls since reset (tests)
    QHash<QString, qint64> m_playRecord;
    QHash<QString, QHash<QString, qint64>> m_ownRecords;
    bool m_holdLastPlayed = false;
    bool m_failLastPlayed = false;
    QString m_heldFor; // the profile of the read that is held
    int m_lastPlayedReads = 0;
    int m_lastPlayedDelayMs = 0;
    int m_lastLimit = 0; // the session limit of the last one
    QString m_failClear;
    QString m_failRefresh;
    QVariantMap m_presence;
    int m_presenceCount = 0;
};
