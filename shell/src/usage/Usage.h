#pragma once

#include "UsageBackend.h"

#include <QObject>
#include <QPair>
#include <QQmlEngine>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include <QSet>

#include <memory>
#include <optional>

// QML face of the play ledger (T-247, org.ruyaos.Session1): what the active profile played, for
// the Activity pages, and when it last played each item, for Library. It asks for the active profile
// only (the service refuses anything else) and forgets everything when the profile changes. Backend: RUYA_SERVICES picks it (ServicesChoice.h).
//
// The numbers the pages show are computed here (UsageStats) from the service's day rows and
// sessions; the words are the pages' (DurationText and qsTr).
class Usage : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // The active profile's ledger has been read (false while loading, after a failure, and with no profile).
    Q_PROPERTY(bool ready READ isReady NOTIFY readyChanged)
    // "ok" | the failing status of the last read ("failed", "not-allowed", ...); "" before the first.
    Q_PROPERTY(QString status READ status NOTIFY readyChanged)
    // Today's date "YYYY-MM-DD" in the device time zone, as the service says.
    Q_PROPERTY(QString today READ today NOTIFY dataChanged)
    // Nothing recorded for this profile yet (or it was cleared).
    Q_PROPERTY(bool empty READ isEmpty NOTIFY dataChanged)
    Q_PROPERTY(QVariantMap week READ week NOTIFY dataChanged)
    Q_PROPERTY(QVariantList top READ top NOTIFY dataChanged)
    Q_PROPERTY(QVariantList history READ history NOTIFY dataChanged)
    Q_PROPERTY(QVariantMap highlights READ highlights NOTIFY dataChanged)
    // The history list ends before the ledger's oldest session: loadMore() reads the next page.
    Q_PROPERTY(bool more READ hasMore NOTIFY dataChanged)
    // The history holds the most the service lists (kMaxSessions): older sessions exist but cannot be shown.
    Q_PROPERTY(bool capped READ isCapped NOTIFY dataChanged)
    // An answer about the last played times came only after the wait for it had ended (awaitsLastPlayed). It is held until
    // takeLastPlayed, or the next change of who is in front (reportPresence), so that rows on the screen do not change
    // under the player. The Shell decides.
    Q_PROPERTY(bool lastPlayedHeld READ isLastPlayedHeld NOTIFY lastPlayedHeldChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Usage(std::unique_ptr<UsageBackend> backend, QObject *parent = nullptr);
    ~Usage() override;

    static Usage *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isReady() const { return m_ready; }
    QString status() const { return m_status; }
    QString today() const { return m_today; }
    bool isEmpty() const { return m_rows.isEmpty() && m_sessions.isEmpty(); }
    QVariantMap week() const { return m_week; }
    QVariantList top() const { return m_top; }
    QVariantList history() const { return m_history; }
    QVariantMap highlights() const { return m_highlights; }
    bool isMock() const { return m_backend->isMock(); }
    bool hasMore() const { return m_more; }
    bool isCapped() const { return m_capped; }

    // The service lists at most this many sessions (MAX_LIST in ruya-session); the history pages in 60 at a time.
    static constexpr int kPageSize = 60;
    static constexpr int kMaxSessions = 1000;

    // How long whoever shows the order of play waits for the first answer after a sign-in.
    static constexpr int kLastPlayedWaitMs = 2000;

    // When the active profile last played each item (Session1 GetLastPlayed), for `Library`, which gives its items one
    // last played time (RUY-2120). Read at the sign-in, when an app of the profile ends, after a clear and when the service
    // comes back; one that could not be read counts as empty and is read again at the next change of who is in front.
    // awaitsLastPlayed: `profile` is signed in and its first answer may still come (at most kLastPlayedWaitMs).
    // lastPlayed: unix seconds, 0 for never or not `profile`'s record.
    bool awaitsLastPlayed(const QString &profile) const;
    qint64 lastPlayed(const QString &profile, const QString &item) const;
    bool isLastPlayedHeld() const { return m_lastPlayedHeld.has_value(); }
    Q_INVOKABLE void takeLastPlayed();
    // Mock only, for the mock Library: the last played times its scenario gives every profile.
    void mockSetPlayRecord(const QHash<QString, qint64> &times);

    // Reads the active profile's ledger again.
    Q_INVOKABLE void refresh();
    // An Activity page tells whether it is on screen (RUY-48). The ledger is read again when one
    // appears, and on UsageChanged (every 30 s while a game runs) only while at least one is shown.
    Q_INVOKABLE void setWatching(QObject *page, bool on);
    // The history asks for its next page (60 more sessions); a no-op when `more` is false.
    Q_INVOKABLE void loadMore();
    // One app's numbers: { total, sessions, first, last, longest, average, strip, playedDays }.
    Q_INVOKABLE QVariantMap game(const QString &appId) const;
    // Deletes the active profile's history; the answer comes as clearFinished.
    Q_INVOKABLE void clearHistory();
    // The shell reports who is in front. `instance` is the foreground app's ("" for the shell);
    // attention is "active" | "idle" | "locked" | "suspended". The active profile is added here.
    Q_INVOKABLE void reportPresence(const QString &instance, const QString &attention);
    // How many days ago a "YYYY-MM-DD" day was, counted from today (0 = today); -1 if unknown.
    Q_INVOKABLE int daysAgo(const QString &day) const;

    // Tests only, and only with the mock backend (otherwise no-ops).
    Q_INVOKABLE void mockReset();
    // Replaces a profile's sessions: [{ appId, start (unix s), seconds, reason?, day "YYYY-MM-DD" }].
    Q_INVOKABLE void mockSetData(const QString &profile, const QVariantList &sessions, const QString &today);
    Q_INVOKABLE void mockSeedDemo(const QString &profile, const QString &today);
    // What GetLastPlayed answers for `profile` from now on, instead of the mock Library's times: { item id: unix seconds };
    // its mockSetData sessions count too.
    Q_INVOKABLE void mockSetLastPlayed(const QString &profile, const QVariantMap &times);
    Q_INVOKABLE void mockHoldLastPlayed(bool hold);  // no answer until it is ended
    Q_INVOKABLE void mockLastPlayedDelayed(int ms); // asked for now, answered `ms` later with what is true now
    Q_INVOKABLE void mockFailLastPlayed(bool fail);
    Q_INVOKABLE int mockLastPlayedReads() const;     // GetLastPlayed calls since mockReset
    Q_INVOKABLE void mockRefreshDelayed(int ms);
    Q_INVOKABLE void mockFailNextClear(const QString &status);
    Q_INVOKABLE void mockFailNextRefresh(const QString &status); // the next read answers with this status
    Q_INVOKABLE void mockTouch(const QString &profile); // UsageChanged
    Q_INVOKABLE int mockPendingReplies() const;
    Q_INVOKABLE int mockReadCount() const;  // reads started since mockReset
    Q_INVOKABLE int mockLastLimit() const;  // the session limit of the last one
    Q_INVOKABLE QVariantMap mockLastPresence() const;
    Q_INVOKABLE int mockPresenceCount() const;

signals:
    void readyChanged();
    void dataChanged();
    void lastPlayedChanged();
    void lastPlayedHeldChanged();
    // status: "ok" | "not-allowed" | "failed" ...; the data is read again after "ok".
    void clearFinished(const QString &status);

private:
    void onLoaded(const QString &profile, const UsageSnapshot &snapshot);
    void forget();
    void onProfileChanged();
    // AtOnce: its answer is shown when it comes. Quietly: it is held when nothing is known yet and the wait is over.
    enum class Show { AtOnce, Quietly };
    void readLastPlayed(Show show);
    void onLastPlayedRead(const QString &profile, const QString &status, const QHash<QString, qint64> &times);
    void setLastPlayedHeld(const std::optional<QHash<QString, qint64>> &times);
    void onAppExited(const QString &instance, const QString &reason);
    QString activeProfile() const;

    std::unique_ptr<UsageBackend> m_backend;
    QQmlEngine *m_engine = nullptr;
    QString m_lastPlayedOf;                  // whose record m_lastPlayed is; "" until the first answer or the end of the wait
    QHash<QString, qint64> m_lastPlayed;
    QHash<QString, qint64> m_justEnded;      // ended after the last answer: when, until the answer that knows of it
    std::optional<QHash<QString, qint64>> m_lastPlayedHeld;
    bool m_lastPlayedKnown = false;          // an "ok" answer is in m_lastPlayed
    bool m_lastPlayedFailed = false;         // the last read failed
    Show m_show = Show::Quietly;             // for the read that is under way
    QTimer m_lastPlayedWait;
    QPair<QString, QString> m_presence;      // the last reported instance and attention
    bool m_ready = false;
    QString m_status;
    QString m_today;
    QVariantList m_rows;
    QVariantList m_sessions;
    QVariantMap m_week;
    QVariantList m_top;
    QVariantList m_history;
    QVariantMap m_highlights;
    int m_pages = 1;      // pages of the history asked for
    bool m_more = false;
    bool m_capped = false;
    QSet<QObject *> m_watchers;
    QSet<QObject *> m_known;      // pages `destroyed` is connected for
    bool m_pageRequested = false; // loadMore() waits for its reply
};
