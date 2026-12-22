#pragma once

#include <QByteArray>
#include <QCache>
#include <QHash>
#include <QImage>
#include <QMutex>
#include <QSize>
#include <QString>
#include <QStringList>

#include <atomic>
#include <functional>
#include <memory>

// The parts of the kit's box art (ADR-048 A33.8, RUY-1800) that know nothing of D-Bus or of QML: the picture's
// checks and its decoding, one card's request, and the cache. BoxArtLoader asks the door, BoxArtProvider answers
// the URLs of RomsManage.artUrl().
namespace ruya::boxart {

// The provider's name in RomsManage.artUrl()'s URLs. Not promised to apps.
inline constexpr char ProviderName[] = "ruya-box-art";

// The ids of one OpenArt call. The door takes 32 (ADR-048 A33), but each cover comes with an fd, and libdbus, which
// QtDBus uses, reads at most 16 fds in one message unless the program raises that: at the 17th it drops the app's
// connection, for every later call too (tests/tst_artbus.cpp).
inline constexpr int MaxIds = 16;
inline constexpr qint64 MaxFileBytes = 8LL * 1024 * 1024;     // what the service stores at most (ruya-play-art)
inline constexpr int MaxSide = 1024;                          // and the longest side it keeps
inline constexpr qsizetype MaxCacheBytes = 64LL * 1024 * 1024;

// The door's forms (ruya_ids::valid_entry_id, valid_art_token).
bool isEntryId(const QString &id);
bool isArtToken(const QString &token);

// A cover as it came: the file's bytes, which serve every size it is drawn at, and their format.
struct Picture
{
    QByteArray bytes;
    QByteArray format;
};

// Why `picture` is no cover ("" when it is one): its size in bytes, its format and its sides, read from the header
// before anything is decoded.
QString problemOf(const Picture &picture);
// The format and the sides of a cover without a problem: "webp, 600 x 900".
QString formOf(const Picture &picture);

// The picture, scaled down to cover `wanted` (a side of 0 follows the other; never scaled up); null when it does
// not decode.
QImage decode(const Picture &picture, const QSize &wanted);

// One card's wait for a cover. Answered once, by whoever is first: the loader's worker, a refusal, or the card
// that is gone. Any thread.
class Request
{
public:
    using Answer = std::function<void(const QImage &)>;   // null: no picture. Runs under the lock: it only hands over.

    Request(const QString &id, const QString &token, const QSize &size, Answer answer);

    const QString id;
    const QString token;
    const QSize size;

    void finish(const QImage &image);
    // The card is gone: answered with nothing now, and nobody works for it any more.
    void cancel();
    bool isDone() const { return m_done; }
    // The receiver ends: no answer runs once this returned.
    void detach();

private:
    QMutex m_mutex;
    Answer m_answer;
    std::atomic_bool m_done = false;
};

using RequestPtr = std::shared_ptr<Request>;

// The covers' bytes by (id, token), the least recently used out beyond the limit. In memory only. Any thread.
class Cache
{
public:
    explicit Cache(qsizetype maxBytes = MaxCacheBytes);

    // Null bytes when it is not there.
    Picture find(const QString &id, const QString &token);
    // Keeps `picture`, unless its entry was dropped since `epoch`: a cover read during "Delete artwork" stays out.
    void put(const QString &id, const QString &token, const Picture &picture, int epoch);
    void drop(const QStringList &ids);
    void clear();
    int epoch() const { return m_epoch; }
    qsizetype bytes() const;

private:
    mutable QMutex m_mutex;
    QCache<QString, Picture> m_pictures;
    std::atomic_int m_epoch = 0;
    int m_clearedAt = 0;               // the epoch of the last clear()
    QHash<QString, int> m_dropped;     // and of each id dropped since
};

using CachePtr = std::shared_ptr<Cache>;

// Decodes `picture` for `request` on a worker thread.
void decodeFor(const RequestPtr &request, const Picture &picture);

} // namespace ruya::boxart
