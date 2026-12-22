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
    int collectMs = 16;   // a screen's cards ask together: one call
    int burst = 10;
    int refillMs = 500;
    int keep = 5;
    int busyMs = 500;     // after "busy"
    int tries = 5;        // of one card whose calls are "busy" or "rate-limited"
};

// Turns cards' requests into OpenArt calls (ADR-048 A33): one call open at a time, up to MaxIds ids, what was asked for
// last first (on a scroll, that is what is on screen now), nothing for a card that is gone. An id the door left out
// is not asked for again with that token until entriesChanged() or listed() names it. The files are read, checked
// and decoded on worker threads. GUI thread, except where a member says otherwise.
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

private:
    struct Waiting
    {
        RequestPtr request;
        bool asked = false;   // in the open call
        quint64 wave = 0;     // the requests of one collectMs
        int tries = 0;        // its calls that were "busy" or "rate-limited"
    };

    void pump();
    QStringList nextBatch();
    void refill();
    // Ends the requests the open call asked for.
    void endAsked();
    // A worker is done with `id`; `refused`: the tokens its bytes are no cover for.
    void readingDone(const QString &id, const QStringList &refused);
    void leaveOut(const QString &id, const QString &token);

    CachePtr m_cache;
    Send m_send;
    Pace m_pace;
    QTimer m_timer;                             // the next pump()
    QList<Waiting> m_waiting;
    quint64 m_wave = 0;
    QStringList m_open;                         // the ids of the open call
    int m_openEpoch = 0;
    QSet<QString> m_reading;                    // ids a worker reads now
    QHash<QString, QSet<QString>> m_leftOut;    // tokens by id
    double m_tokens;
    QElapsedTimer m_clock;
};

} // namespace ruya::boxart
