#pragma once

#include "RequestSequence.h"

#include <QHash>
#include <QObject>
#include <QString>
#include <QVariantList>

// What one refresh of the play ledger returns (org.ruyaos.Session1: GetTotals + ListSessions).
// Rows and sessions are plain maps with camelCase keys:
//   row     { appId, day "YYYY-MM-DD", seconds, sessions, longest, first, last }
//   session { appId, appVersion, start, end, seconds, reason, day, open }
struct UsageSnapshot
{
    QString status = QStringLiteral("ok");
    QString today; // "YYYY-MM-DD" in the device time zone
    QVariantList rows;
    QVariantList sessions;
    int limit = 60; // how many sessions were asked for (RUY-48): fewer back means that was all of them
};

// Transport behind the Usage QML singleton (T-247): the ledger of ruya-session over D-Bus, or an
// in-memory mock. Results arrive asynchronously through signals.
class UsageBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Reads the ledger of `profile` (the active profile only), the newest `limit` sessions of it.
    virtual void refresh(const QString &profile, int limit) = 0;
    // Asks when `profile` (the active one) last played each item (GetLastPlayed).
    virtual void readLastPlayed(const QString &profile) = 0;
    // Deletes the profile's history (its own, the active one).
    virtual void clearHistory(const QString &profile) = 0;
    // The shell tells who is in front: attention is "active" | "idle" | "locked" | "suspended".
    virtual void reportPresence(const QString &profile, const QString &instance, const QString &attention) = 0;

signals:
    void loaded(const QString &profile, const UsageSnapshot &snapshot);
    // The answer of readLastPlayed: Library1 item id to unix seconds, empty unless status is "ok". Only of the last call:
    // one that was asked before a game ended or the history was cleared does not know of it.
    void lastPlayedRead(const QString &profile, const QString &status, const QHash<QString, qint64> &times);
    // The service is there (again): what could not be read can be asked for.
    void serviceAppeared();
    // status: see api/dbus/org.ruyaos.Session1.xml
    void clearFinished(const QString &profile, const QString &status);
    // UsageChanged: the ledger of `profile` has new data.
    void usageChanged(const QString &profile);

protected:
    // Replies can arrive out of order: number each refresh when it is sent, report only the
    // newest outcome so far (RequestSequence.h, T-181; a failure counts, T-191).
    quint64 beginRefresh() { return m_seq.begin(); }
    void deliver(quint64 request, const QString &profile, const UsageSnapshot &snapshot)
    {
        if (m_seq.accept(request))
            emit loaded(profile, snapshot);
    }

    quint64 beginLastPlayed() { return m_lastPlayedSeq.begin(); }
    void deliverLastPlayed(quint64 request, const QString &profile, const QString &status, const QHash<QString, qint64> &times)
    {
        if (m_lastPlayedSeq.acceptLatest(request))
            emit lastPlayedRead(profile, status, times);
    }

private:
    RequestSequence m_lastPlayedSeq;
    RequestSequence m_seq;
};
