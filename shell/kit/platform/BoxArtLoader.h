#pragma once

#include "BoxArt.h"

#include <QElapsedTimer>
#include <QHash>
#include <QObject>
#include <QSet>
#include <QTimer>
#include <QVariantList>

#include <functional>

namespace ruya::boxart {

// How the loader asks. The door gives an app a burst of 10 calls, then 2 a second, for all of them
// (Platform1.xml, Limits): art leaves `keep` of them to Play, Delete and the rest.
struct Pace
{
    int collectMs = 16;   // a screen's cards ask together: a call waits until none has asked for so long,
    int collectMostMs = 100;   // but not longer than this for its first card, nor once it is full
    int burst = 10;
    int refillMs = 500;
    int keep = 5;
    int busyMs = 500;     // after "busy"
    int tries = 5;        // of one card whose calls are "busy" or "rate-limited"
};

// Turns cards' requests into OpenArt calls (ADR-048 A33): one call open at a time, up to MaxIds ids, what was asked for
// last first (on a scroll, that is what is on screen now), nothing for a card that is gone. An id the door left out
// is not asked for again with that token until entriesChanged() or listed() names it. An Image does not load a URL
// twice, so those two also start a new turn() for each cover that ended without a picture, which RomsManage.artUrl()
// puts in its URL: the cards that read it again ask again, and a cover that is there keeps its URL. The files are read,
// checked and decoded on worker threads. GUI thread, except where a member says otherwise.
class Loader : public QObject
{
    Q_OBJECT

public:
    // Sends OpenArt(ids); its answer comes to answered().
    using Send = std::function<void(const QStringList &ids)>;

    Loader(CachePtr cache, Send send, Pace pace = {}, QObject *parent = nullptr);
    ~Loader() override;

    CachePtr cache() const { return m_cache; }

    // A card wants a cover: from the cache, or from the door.
    void want(const RequestPtr &request);
    // OpenArt's answer: its status and its records ({id, token, file}, file a DoorFilePtr).
    void answered(const QString &status, const QVariantList &records);
    // Another call of the app took a token of the door's rate.
    void spent();
    // EntriesChanged: the covers of these entries are dropped and may be asked for again. None: all of them.
    void entriesChanged(const QStringList &ids);
    // The app lists entries anew (a page was opened): what was left out may be asked for again. None: all of them.
    void listed(const QStringList &ids);
    // How often this cover was given another chance after it ended without a picture.
    int turn(const QString &id, const QString &token) const;
    // The requests that wait for a call or for the open one's answer.
    int waiting() const;

private:
    struct Waiting
    {
        RequestPtr request;
        bool asked = false;   // in the open call
        quint64 wave = 0;     // the requests between two calls
        qint64 at = 0;        // when it asked, by m_age
        int tries = 0;        // its calls that were "busy" or "rate-limited"
    };

    // The timer is up or the call is full: sends the call, or goes on collecting. Always an event of its own, behind
    // the requests that came while the GUI thread was at work, so those are counted first.
    void due();
    // Sees to it that due() comes: at once for a full call, else by the timer.
    void collect();
    // How long to wait for more cards, -1 when the call is full.
    int collectFor() const;
    // No call before `ms` are over, whoever asks meanwhile.
    void pauseFor(int ms);
    void pump();
    QStringList nextBatch();
    void refill();
    // Ends the requests the open call asked for.
    void endAsked();
    // What a worker made of one file: the tokens it was asked for with, and its picture's form ("webp, 600 x 900"),
    // "" when it is no cover, null when every card was gone and it was not read.
    // `drawn`: a card got its picture.
    struct Reading
    {
        QStringList tokens;
        QString form;
        bool drawn = false;
    };
    void readingDone(const QString &id, const Reading &reading);
    // Ends the waits without a picture.
    void endWithout(const Waiting &w, bool leftOut);
    void without(const QString &id, const QString &token, bool leftOut);
    bool isLeftOut(const QString &id, const QString &token) const;

    CachePtr m_cache;
    Send m_send;
    Pace m_pace;
    QTimer m_timer;                             // the next due()
    bool m_paused = false;                      // it runs for pauseFor()
    QElapsedTimer m_age;
    QList<Waiting> m_waiting;
    quint64 m_wave = 0;
    QStringList m_open;                         // the ids of the open call
    int m_openEpoch = 0;
    QSet<QString> m_reading;                    // ids a worker reads now
    // The covers that ended without a picture, tokens by id; true: left out, not to be asked for again.
    QHash<QString, QHash<QString, bool>> m_without;
    QHash<QString, QHash<QString, int>> m_turns;
    bool m_said = false;                        // the first cover's line is in the log
    double m_tokens;
    QElapsedTimer m_clock;
};

} // namespace ruya::boxart
