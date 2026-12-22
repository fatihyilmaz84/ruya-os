#include "BoxArtLoader.h"

#include "DoorFile.h"

#include <QCoreApplication>
#include <QPointer>
#include <QThreadPool>
#include <QVariantMap>

#include <algorithm>
#include <cmath>
#include <limits>
#include <utility>

namespace ruya::boxart {

namespace {

constexpr qsizetype MaxWithout = 4096;   // ids remembered; the memory starts over beyond this

} // namespace

Loader::Loader(CachePtr cache, Send send, Pace pace, QObject *parent)
    : QObject(parent)
    , m_cache(std::move(cache))
    , m_send(std::move(send))
    , m_pace(pace)
    , m_tokens(pace.burst)
{
    m_clock.start();
    m_age.start();
    m_timer.setSingleShot(true);
    connect(&m_timer, &QTimer::timeout, this, &Loader::due, Qt::QueuedConnection);
}

Loader::~Loader()
{
    for (const Waiting &w : std::as_const(m_waiting))
        w.request->finish(QImage());
}

void Loader::want(const RequestPtr &request)
{
    if (request->isDone())
        return;
    if (const Picture picture = m_cache->find(request->id, request->token); !picture.bytes.isEmpty()) {
        decodeFor(request, picture);
        return;
    }
    if (isLeftOut(request->id, request->token)) {
        request->finish(QImage());
        return;
    }
    m_waiting.append({request, false, m_wave, m_age.elapsed()});
    collect();
}

int Loader::collectFor() const
{
    QSet<QString> ids;
    qint64 first = std::numeric_limits<qint64>::max();
    qint64 last = 0;
    for (const Waiting &w : m_waiting) {
        if (w.request->isDone() || m_reading.contains(w.request->id))
            continue;
        ids.insert(w.request->id);
        first = std::min(first, w.at);
        last = std::max(last, w.at);
    }
    if (ids.size() >= MaxIds)
        return -1;
    if (ids.isEmpty())
        return 0;
    return int(std::max(qint64(0), std::min(last + m_pace.collectMs, first + m_pace.collectMostMs) - m_age.elapsed()));
}

void Loader::collect()
{
    // With a call open, its answer goes on: never two at once.
    if (!m_open.isEmpty() || m_paused || m_waiting.isEmpty())
        return;
    if (const int ms = collectFor(); ms < 0) {
        m_timer.stop();
        QMetaObject::invokeMethod(this, &Loader::due, Qt::QueuedConnection);
    } else if (!m_timer.isActive()) {
        m_timer.start(ms);
    }
}

void Loader::pauseFor(int ms)
{
    m_paused = true;
    m_timer.start(ms);
}

void Loader::due()
{
    if (!m_open.isEmpty() || m_timer.isActive())   // started again while this was on its way
        return;
    if (!std::exchange(m_paused, false)) {
        if (const int ms = collectFor(); ms > 0) {
            m_timer.start(ms);
            return;
        }
    }
    pump();
}

void Loader::spent()
{
    refill();
    m_tokens = std::max(0.0, m_tokens - 1);
}

void Loader::refill()
{
    m_tokens = std::min(double(m_pace.burst), m_tokens + double(m_clock.restart()) / m_pace.refillMs);
}

QStringList Loader::nextBatch()
{
    m_waiting.removeIf([](const Waiting &w) { return w.request->isDone(); });
    std::stable_sort(m_waiting.begin(), m_waiting.end(), [](const Waiting &a, const Waiting &b) { return a.wave > b.wave; });
    QStringList ids;
    for (const Waiting &w : std::as_const(m_waiting)) {
        if (ids.size() == MaxIds)
            break;
        if (!ids.contains(w.request->id) && !m_reading.contains(w.request->id))
            ids.append(w.request->id);
    }
    return ids;
}

void Loader::pump()
{
    m_timer.stop();
    ++m_wave;
    const QStringList ids = nextBatch();
    if (ids.isEmpty())
        return;
    refill();
    const double missing = m_pace.keep + 1 - m_tokens;
    if (missing > 0) {
        pauseFor(std::max(1, int(std::ceil(missing * m_pace.refillMs))));
        return;
    }
    for (Waiting &w : m_waiting)
        w.asked = ids.contains(w.request->id);
    m_open = ids;
    m_openEpoch = m_cache->epoch();
    spent();
    m_send(ids);
}

void Loader::endAsked()
{
    for (const Waiting &w : std::as_const(m_waiting)) {
        if (w.asked)
            endWithout(w, false);
    }
    m_waiting.removeIf([](const Waiting &w) { return w.asked; });
}

void Loader::answered(const QString &status, const QVariantList &records)
{
    QStringList asked = std::exchange(m_open, {});
    const bool limited = status == QLatin1String("rate-limited");
    if (limited || status == QLatin1String("busy")) {
        if (limited)
            m_tokens = 0;   // the door knows better: pump() waits until some are back
        for (Waiting &w : m_waiting)
            w.tries += w.asked ? 1 : 0;
        m_waiting.removeIf([this](const Waiting &w) {
            if (w.tries < m_pace.tries)
                return false;
            endWithout(w, false);   // not "no art": a card that comes back asks again
            return true;
        });
        pauseFor(m_pace.busyMs);
        return;
    }
    if (status != QLatin1String("ok")) {
        qWarning("ruya-platform-binding: OpenArt: %s", qPrintable(status));
        endAsked();
        collect();
        return;
    }
    for (const QVariant &r : records) {
        const QVariantMap record = r.toMap();
        const QString id = record.value(QStringLiteral("id")).toString();
        const QString token = record.value(QStringLiteral("token")).toString();
        DoorFilePtr file = record.value(QStringLiteral("file")).value<DoorFilePtr>();
        if (!file || !isArtToken(token) || !asked.removeOne(id))
            continue;
        QList<RequestPtr> requests;
        m_waiting.removeIf([&](const Waiting &w) {
            if (!w.asked || w.request->id != id)
                return false;
            if (!w.request->isDone())
                requests.append(w.request);
            return true;
        });
        m_reading.insert(id);
        QThreadPool::globalInstance()->start([self = QPointer<Loader>(this), cache = m_cache, epoch = m_openEpoch, id, token,
                                              file = std::move(file), requests]() mutable {
            Reading reading;
            // Closed unread when every card that wanted it is gone.
            if (std::any_of(requests.cbegin(), requests.cend(), [](const RequestPtr &q) { return !q->isDone(); })) {
                Picture picture{file->read(MaxFileBytes + 1), file->format()};
                file.reset();
                const QString problem = problemOf(picture);
                if (problem.isEmpty()) {
                    picture.bytes.squeeze();   // a read keeps room for all it may read: the cache counts bytes
                    cache->put(id, token, picture, epoch);
                } else {
                    qWarning("ruya-platform-binding: the box art of %s: %s", qPrintable(id), qPrintable(problem));
                }
                reading.form = problem.isEmpty() ? formOf(picture) : QLatin1String("");
                reading.tokens.append(token);
                for (const RequestPtr &q : std::as_const(requests)) {
                    reading.tokens.append(q->token);
                    if (q->isDone())
                        continue;
                    const QImage image = problem.isEmpty() ? decode(picture, q->size) : QImage();
                    if (!image.isNull())
                        reading.drawn = true;
                    else if (problem.isEmpty())
                        qWarning("ruya-platform-binding: the box art of %s: it does not decode", qPrintable(id));
                    q->finish(image);
                }
            }
            file.reset();
            // Through the application, never through `self`, which may end while this runs.
            if (qApp) {
                QMetaObject::invokeMethod(qApp, [self, id, reading] {
                    if (self)
                        self->readingDone(id, reading);
                }, Qt::QueuedConnection);
            }
        });
    }
    // What is left was left out: no picture, and no further question about these tokens.
    for (const Waiting &w : std::as_const(m_waiting)) {
        if (w.asked && asked.contains(w.request->id))
            endWithout(w, true);
    }
    m_waiting.removeIf([](const Waiting &w) { return w.asked; });
    m_waiting.removeIf([this](const Waiting &w) {   // a card that asked the same during the call
        if (!isLeftOut(w.request->id, w.request->token))
            return false;
        w.request->finish(QImage());
        return true;
    });
    collect();
}

void Loader::endWithout(const Waiting &w, bool leftOut)
{
    without(w.request->id, w.request->token, leftOut);
    w.request->finish(QImage());
}

void Loader::without(const QString &id, const QString &token, bool leftOut)
{
    if (m_without.size() >= MaxWithout)
        m_without.clear();
    m_without[id].insert(token, leftOut);
}

bool Loader::isLeftOut(const QString &id, const QString &token) const
{
    return m_without.value(id).value(token);
}

int Loader::turn(const QString &id, const QString &token) const
{
    return m_turns.value(id).value(token);
}

int Loader::waiting() const
{
    return int(std::count_if(m_waiting.cbegin(), m_waiting.cend(), [](const Waiting &w) { return !w.request->isDone(); }));
}

void Loader::readingDone(const QString &id, const Reading &reading)
{
    m_reading.remove(id);
    for (const QString &token : reading.tokens) {
        if (reading.form.isEmpty())
            without(id, token, true);
        else if (const auto it = m_without.find(id); it != m_without.end())
            it->remove(token);   // it is there after all: its URL stays as it is
    }
    if (reading.drawn && !m_said) {
        m_said = true;
        qInfo("ruya-platform-binding: box art: the first cover is decoded (%s)", qPrintable(reading.form));
    }
    // Cards that asked for it meanwhile.
    QList<RequestPtr> later;
    m_waiting.removeIf([&](const Waiting &w) {
        if (w.asked || w.request->id != id)
            return false;
        later.append(w.request);
        return true;
    });
    for (const RequestPtr &request : std::as_const(later))
        want(request);
}

void Loader::entriesChanged(const QStringList &ids)
{
    if (ids.isEmpty())
        m_cache->clear();
    else
        m_cache->drop(ids);
    listed(ids);
}

void Loader::listed(const QStringList &ids)
{
    const QStringList again = ids.isEmpty() ? m_without.keys() : ids;
    for (const QString &id : again) {
        const QHash<QString, bool> tokens = m_without.take(id);
        for (auto it = tokens.cbegin(); it != tokens.cend(); ++it)
            ++m_turns[id][it.key()];
    }
}

} // namespace ruya::boxart
