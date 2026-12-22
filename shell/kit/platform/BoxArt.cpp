#include "BoxArt.h"

#include <QBuffer>
#include <QImageReader>
#include <QThreadPool>

#include <algorithm>
#include <cmath>
#include <utility>

namespace ruya::boxart {

namespace {

constexpr qsizetype MaxDropped = 4096;   // dropped ids remembered (Cache::m_dropped)
constexpr int MaxTokenLength = 16;   // ruya_ids::MAX_ART_TOKEN

QString keyOf(const QString &id, const QString &token)
{
    return id + QLatin1Char('/') + token;
}

// A reader of `picture` in its own format only: the bytes never choose the decoder.
struct Reader
{
    explicit Reader(const Picture &picture)
    {
        buffer.setData(picture.bytes);
        buffer.open(QIODevice::ReadOnly);
        reader.setAutoDetectImageFormat(false);
        reader.setFormat(picture.format);
        reader.setDevice(&buffer);
    }

    QBuffer buffer;
    QImageReader reader;
};

} // namespace

bool isEntryId(const QString &id)
{
    return id.size() == 32 && std::all_of(id.cbegin(), id.cend(), [](QChar c) {
        return (c >= u'0' && c <= u'9') || (c >= u'a' && c <= u'f');
    });
}

bool isArtToken(const QString &token)
{
    return !token.isEmpty() && token.size() <= MaxTokenLength && std::all_of(token.cbegin(), token.cend(), [](QChar c) {
        return (c >= u'0' && c <= u'9') || (c >= u'a' && c <= u'z');
    });
}

QString problemOf(const Picture &picture)
{
    if (picture.bytes.isEmpty())
        return QStringLiteral("it cannot be read");
    if (picture.bytes.size() > MaxFileBytes)
        return QStringLiteral("it is over %1 bytes").arg(MaxFileBytes);
    const QSize size = Reader(picture).reader.size();
    if (size.isEmpty())
        return QStringLiteral("it is no %1 picture").arg(QString::fromLatin1(picture.format));
    if (size.width() > MaxSide || size.height() > MaxSide)
        return QStringLiteral("it is %1 x %2 pixels, over %3").arg(size.width()).arg(size.height()).arg(MaxSide);
    return {};
}

QString formOf(const Picture &picture)
{
    const QSize size = Reader(picture).reader.size();
    return QStringLiteral("%1, %2 x %3").arg(QString::fromLatin1(picture.format)).arg(size.width()).arg(size.height());
}

QImage decode(const Picture &picture, const QSize &wanted)
{
    Reader r(picture);
    const QSize size = r.reader.size();
    if (size.isEmpty())
        return {};
    const qreal scale = std::max(wanted.width() > 0 ? qreal(wanted.width()) / size.width() : 0,
                                 wanted.height() > 0 ? qreal(wanted.height()) / size.height() : 0);
    if (scale > 0 && scale < 1)
        r.reader.setScaledSize(QSize(int(std::ceil(size.width() * scale)), int(std::ceil(size.height() * scale))));
    return r.reader.read();
}

Request::Request(const QString &id, const QString &token, const QSize &size, Answer answer)
    : id(id)
    , token(token)
    , size(size)
    , m_answer(std::move(answer))
{
}

void Request::finish(const QImage &image)
{
    QMutexLocker lock(&m_mutex);
    m_done = true;
    if (const Answer answer = std::exchange(m_answer, nullptr))
        answer(image);
}

void Request::cancel()
{
    finish(QImage());
}

void Request::detach()
{
    QMutexLocker lock(&m_mutex);
    m_done = true;
    m_answer = nullptr;
}

Cache::Cache(qsizetype maxBytes)
    : m_pictures(maxBytes)
{
}

Picture Cache::find(const QString &id, const QString &token)
{
    QMutexLocker lock(&m_mutex);
    const Picture *found = m_pictures.object(keyOf(id, token));
    return found ? *found : Picture();
}

void Cache::put(const QString &id, const QString &token, const Picture &picture, int epoch)
{
    QMutexLocker lock(&m_mutex);
    if (epoch >= m_clearedAt && epoch >= m_dropped.value(id))
        m_pictures.insert(keyOf(id, token), new Picture(picture), picture.bytes.size());
}

void Cache::drop(const QStringList &ids)
{
    QMutexLocker lock(&m_mutex);
    ++m_epoch;
    if (m_dropped.size() + ids.size() > MaxDropped) {
        m_dropped.clear();
        m_clearedAt = m_epoch;   // the covers being read now stay out, each asked for once more
    }
    for (const QString &id : ids)
        m_dropped.insert(id, m_epoch);
    const QList<QString> keys = m_pictures.keys();
    for (const QString &key : keys) {
        if (ids.contains(key.section(QLatin1Char('/'), 0, 0)))
            m_pictures.remove(key);
    }
}

void Cache::clear()
{
    QMutexLocker lock(&m_mutex);
    m_clearedAt = ++m_epoch;
    m_dropped.clear();
    m_pictures.clear();
}

qsizetype Cache::bytes() const
{
    QMutexLocker lock(&m_mutex);
    return m_pictures.totalCost();
}

void decodeFor(const RequestPtr &request, const Picture &picture)
{
    QThreadPool::globalInstance()->start([request, picture] {
        if (!request->isDone())
            request->finish(decode(picture, request->size));
    });
}

} // namespace ruya::boxart
