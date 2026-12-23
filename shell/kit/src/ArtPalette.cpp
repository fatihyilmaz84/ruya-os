#include "ArtPalette.h"

#include "HostHooks_p.h"
#include "Luminance.h"

#include <QBuffer>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QImageReader>
#include <QMetaObject>
#include <QPointer>
#include <QQuickAsyncImageProvider>
#include <QQuickTextureFactory>
#include <QThreadPool>
#include <QUrl>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <memory>
#include <utility>
#include <vector>

namespace {

constexpr int HueBuckets = 12;
constexpr qreal ChromaticMean = 0.015;   // mean pixel weight below this: no dominant hue
constexpr qreal SecondaryShare = 0.30;   // the secondary needs this share of the primary's score

int distance(int a, int b)
{
    const int d = std::abs(a - b);
    return std::min(d, HueBuckets - d);
}

struct Bucket
{
    qreal w = 0, r = 0, g = 0, b = 0;
};

// The colour of buckets i-1..i+1 (weighted mean).
QColor meanOf(const std::array<Bucket, HueBuckets> &buckets, int i)
{
    qreal w = 0, r = 0, g = 0, b = 0;
    for (int k = -1; k <= 1; ++k) {
        const Bucket &x = buckets[(i + k + HueBuckets) % HueBuckets];
        w += x.w;
        r += x.r;
        g += x.g;
        b += x.b;
    }
    if (w <= 0)
        return QColor::fromRgbF(0.5, 0.5, 0.5);
    return QColor::fromRgbF(r / w, g / w, b / w);
}

// Lightness and saturation into the glow's band.
QColor condition(const QColor &c)
{
    float h, s, l;
    c.getHslF(&h, &s, &l);
    if (h < 0)
        h = 0;
    return QColor::fromHslF(h, std::clamp(qreal(s), ArtPalette::MinSaturation, ArtPalette::MaxSaturation),
                            std::clamp(qreal(l), ArtPalette::MinLightness, ArtPalette::MaxLightness));
}

qreal smooth(qreal x, qreal lo, qreal hi)
{
    const qreal t = std::clamp((x - lo) / (hi - lo), 0.0, 1.0);
    return t * t * (3 - 2 * t);
}

// A source the kit reads itself (never a fetcher's): a path starting with "/" or ":" (a resource), a
// drive path ("C:/..." or "C:\...", which QUrl would take for the scheme "c"), file: or qrc:.
bool isLocal(const QString &source)
{
    const auto isAsciiLetter = [](QChar c) { return (c >= u'a' && c <= u'z') || (c >= u'A' && c <= u'Z'); };
    const bool drive = source.size() >= 3 && isAsciiLetter(source[0]) && source[1] == u':'
        && (source[2] == u'/' || source[2] == u'\\');
    return drive || source.startsWith(u'/') || source.startsWith(u':')
        || source.startsWith(QLatin1String("file:"), Qt::CaseInsensitive)
        || source.startsWith(QLatin1String("qrc:"), Qt::CaseInsensitive);
}

// The file to read for a local source: a path, file:// or qrc:/ (":/..").
QString localPath(const QString &source)
{
    if (source.startsWith(QLatin1String("qrc:"), Qt::CaseInsensitive))
        return QLatin1Char(':') + QUrl(source).path();
    if (source.startsWith(QLatin1String("file:"), Qt::CaseInsensitive))
        return QUrl(source).toLocalFile();
    return source;
}

// A picture from a file or from downloaded bytes: refused above 100 megapixels, decoded at a reduced
// size (JPEG decodes small natively) since the sampler looks at 32 x 32 pixels anyway.
QImage decode(QImageReader &reader)
{
    reader.setAutoTransform(true);
    const QSize size = reader.size();
    if (size.isValid() && qint64(size.width()) * size.height() > 100LL * 1000 * 1000)
        return {};
    const int limit = 4 * ArtPalette::SampleSize;
    if (size.isValid() && (size.width() > limit || size.height() > limit))
        reader.setScaledSize(size.scaled(limit, limit, Qt::KeepAspectRatio));
    return reader.read();
}

QImage decodeFile(const QString &path)
{
    QImageReader reader(path);
    return decode(reader);
}

QImage decodeBytes(const QByteArray &bytes)
{
    QByteArray copy = bytes;
    QBuffer buffer(&copy);
    buffer.open(QIODevice::ReadOnly);
    QImageReader reader(&buffer);
    return decode(reader);
}

// From a worker thread: hand the result to the GUI thread through the application object (not through
// `self`, which may be gone while the worker runs), and look at the QPointer only there.
void post(const QPointer<ArtPalette> &self, const QString &source, const ArtColors &colors, qint64 us)
{
    if (!qApp)
        return;
    QMetaObject::invokeMethod(qApp, [self, source, colors, us] {
        if (self)
            ArtPalette::deliver(self.data(), source, colors, us);
    }, Qt::QueuedConnection);
}

// The cells [first, last) of `count` that lie under `start`..`end` (all in cells): those whose centres lie in it and any
// it touches by more than `glyph` (an item over a patch's edge has the patch's light behind its glyph); at least the one
// under its middle.
std::pair<int, int> cellsUnder(int count, qreal start, qreal end, qreal glyph)
{
    int first = count;
    int last = 0;
    for (int c = 0; c < count; ++c) {
        const qreal overlap = std::min<qreal>(c + 1, end) - std::max<qreal>(c, start);
        const bool centreIn = c + 0.5 >= start && c + 0.5 <= end;
        if (centreIn || overlap > glyph) {
            first = std::min(first, c);
            last = std::max(last, c + 1);
        }
    }
    if (last <= first) {
        first = std::clamp(int(std::floor((start + end) / 2)), 0, count - 1);
        last = first + 1;
    }
    return {first, last};
}

// Decodes with `load` and analyses on a worker thread, then hands the result to the GUI thread.
template <typename Load>
void analyseInBackground(const QPointer<ArtPalette> &self, const QString &source, Load load)
{
    QThreadPool::globalInstance()->start([self, source, load] {
        const QImage image = load();
        QElapsedTimer timer;
        timer.start();
        const ArtColors colors = ArtPalette::analyse(image);
        const qint64 us = timer.nsecsElapsed() / 1000;
        post(self, source, colors, us);
    });
}

} // namespace

ArtColors ArtPalette::analyse(const QImage &image)
{
    ArtColors out;
    if (image.isNull() || image.width() < 1 || image.height() < 1)
        return out;

    QImage small = image.width() > SampleSize || image.height() > SampleSize
        ? image.scaled(SampleSize, SampleSize, Qt::KeepAspectRatio, Qt::SmoothTransformation)
        : image;
    // Over black: a transparent pixel is no colour.
    small = small.convertToFormat(QImage::Format_ARGB32_Premultiplied).convertToFormat(QImage::Format_RGB32);

    std::array<Bucket, HueBuckets> buckets{};
    qreal meanV = 0, meanW = 0;
    qreal sumR = 0, sumG = 0, sumB = 0;
    const int count = small.width() * small.height();
    out.lumWidth = small.width();
    out.lumHeight = small.height();
    out.lum.reserve(count);
    for (int y = 0; y < small.height(); ++y) {
        const QRgb *line = reinterpret_cast<const QRgb *>(small.constScanLine(y));
        for (int x = 0; x < small.width(); ++x) {
            out.lum.push_back(float(Luminance::of(line[x])));
            const QColor c = QColor::fromRgb(line[x]);
            float h, s, v;
            c.getHsvF(&h, &s, &v);
            meanV += v;
            sumR += c.redF();
            sumG += c.greenF();
            sumB += c.blueF();
            if (h < 0)
                continue;                            // achromatic: no hue
            const qreal w = s * s * v;
            meanW += w;
            Bucket &bucket = buckets[std::min(HueBuckets - 1, int(h * HueBuckets))];
            bucket.w += w;
            bucket.r += w * c.redF();
            bucket.g += w * c.greenF();
            bucket.b += w * c.blueF();
        }
    }
    meanV /= count;
    meanW /= count;

    out.ok = true;
    if (meanW < ChromaticMean) {
        // No dominant hue: a neutral grey, never louder than NeutralStrengthMax.
        const QColor mean = QColor::fromRgbF(sumR / count, sumG / count, sumB / count);
        const qreal l = std::clamp(qreal(mean.lightnessF()), MinLightness, MaxLightness);
        out.primary = out.secondary = QColor::fromHslF(0, 0, l);
        out.neutral = true;
        out.strength = std::min(NeutralStrengthMax, MinStrength + (1 - MinStrength) * smooth(meanV, 0.05, 0.6));
        return out;
    }

    auto score = [&](int i) {
        return buckets[i].w + 0.5 * (buckets[(i + 1) % HueBuckets].w + buckets[(i + HueBuckets - 1) % HueBuckets].w);
    };
    int best = 0;
    for (int i = 1; i < HueBuckets; ++i) {
        if (score(i) > score(best))
            best = i;
    }
    int second = -1;
    for (int i = 0; i < HueBuckets; ++i) {
        if (distance(i, best) < 3)
            continue;
        if (second < 0 || score(i) > score(second))
            second = i;
    }
    out.primary = condition(meanOf(buckets, best));
    out.secondary = second >= 0 && score(second) >= SecondaryShare * score(best) ? condition(meanOf(buckets, second))
                                                                                 : out.primary;
    // Brightness and how much of the picture is colour set the volume.
    const qreal bright = smooth(meanV, 0.05, 0.5);
    const qreal chroma = std::clamp(0.5 + meanW * 4, 0.5, 1.0);
    out.strength = std::clamp((MinStrength + (1 - MinStrength) * bright) * chroma, MinStrength, 1.0);
    return out;
}

ArtBand ArtPalette::band(const ArtColors &colors, qreal viewAspect, qreal from, qreal to, qreal top, qreal bottom)
{
    const int w = colors.lumWidth;
    const int h = colors.lumHeight;
    if (w < 1 || h < 1 || colors.lum.size() < w * h)
        return {};
    // The visible crop in sample pixels: a view wider than the picture shows a centred strip of its rows, a
    // narrower one a centred strip of its columns.
    const qreal aspect = qreal(w) / h;
    qreal x0 = 0, x1 = w, y0 = 0, y1 = h;
    if (viewAspect > 0 && viewAspect > aspect) {
        const qreal shown = w / viewAspect;
        y0 = (h - shown) / 2;
        y1 = y0 + shown;
    } else if (viewAspect > 0 && viewAspect < aspect) {
        const qreal shown = h * viewAspect;
        x0 = (w - shown) / 2;
        x1 = x0 + shown;
    }
    // The box in sample pixels. Both ways a cell is as wide as it is high on the screen, so one glyph's size serves both.
    const auto at = [](qreal lo, qreal hi, qreal share) { return lo + (hi - lo) * std::clamp(share, qreal(0), qreal(1)); };
    const qreal glyph = (x1 - x0) * GlyphShare;
    const auto [colFrom, colTo] = cellsUnder(w, at(x0, x1, std::min(from, to)), at(x0, x1, std::max(from, to)), glyph);
    const auto [rowFrom, rowTo] = cellsUnder(h, at(y0, y1, std::min(top, bottom)), at(y0, y1, std::max(top, bottom)), glyph);
    std::vector<double> values;
    values.reserve(size_t(rowTo - rowFrom) * (colTo - colFrom));
    for (int y = rowFrom; y < rowTo; ++y) {
        for (int x = colFrom; x < colTo; ++x)
            values.push_back(colors.lum[y * w + x]);
    }
    std::sort(values.begin(), values.end());
    return {Luminance::quantile(values, BandQuantile), Luminance::quantile(values, 1 - BandQuantile),
            Luminance::quantile(values, 0.5)};
}

ArtPalette::ArtPalette(QQmlEngine *engine, QObject *parent)
    : QObject(parent)
    , m_engine(engine)
{
}

ArtPalette::~ArtPalette() = default;

ArtPalette *ArtPalette::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    return new ArtPalette(qmlEngine);
}

const ArtColors *ArtPalette::lookup(const QString &source)
{
    if (source.isEmpty())
        return nullptr;
    const auto it = m_done.constFind(source);
    if (it != m_done.constEnd())
        return &*it;
    if (!m_pending.contains(source)) {
        m_pending.insert(source);
        emit pendingChanged();
        if (isLocal(source))
            startFile(source);
        else
            startFetch(source);
    }
    return nullptr;
}

QVariantMap ArtPalette::colorsOf(const QString &source)
{
    const ArtColors *c = lookup(source);
    if (!c || !c->ok)
        return {};
    return {{QStringLiteral("color"), c->primary},
            {QStringLiteral("secondary"), c->secondary},
            {QStringLiteral("strength"), c->strength},
            {QStringLiteral("neutral"), c->neutral}};
}

QVariantMap ArtPalette::bandOf(const QString &source, qreal viewAspect, qreal from, qreal to, qreal top, qreal bottom)
{
    const ArtColors *c = lookup(source);
    if (!c || !c->ok)
        return {};
    const ArtBand b = band(*c, viewAspect, from, to, top, bottom);
    return {{QStringLiteral("ok"), true},
            {QStringLiteral("high"), b.high},
            {QStringLiteral("low"), b.low},
            {QStringLiteral("mid"), b.mid}};
}

void ArtPalette::finish(const QString &source, const ArtColors &colors, qint64 us)
{
    const bool wasPending = m_pending.remove(source);
    if (m_done.size() >= CacheLimit)
        m_done.clear();
    m_done.insert(source, colors);
    if (colors.ok) {
        ++m_analysed;
        m_lastUs = us;
        emit sampled(source);
    }
    if (wasPending)
        emit pendingChanged();
}

void ArtPalette::startFile(const QString &source)
{
    analyseInBackground(QPointer<ArtPalette>(this), source, [path = localPath(source)] { return decodeFile(path); });
}

void ArtPalette::startImage(const QString &source, const QUrl &url)
{
    auto *provider = m_engine ? dynamic_cast<QQuickAsyncImageProvider *>(m_engine->imageProvider(url.host())) : nullptr;
    if (!provider) {
        finish(source, ArtColors(), 0);
        return;
    }
    const int side = 4 * SampleSize;   // as decode()
    QQuickImageResponse *response = provider->requestImageResponse(
        url.toString(QUrl::RemoveScheme | QUrl::RemoveAuthority).mid(1), QSize(side, side));
    // The response outlives this palette until it is finished, as it does Qt Quick's own images.
    connect(response, &QQuickImageResponse::finished, response, [self = QPointer<ArtPalette>(this), source, response] {
        const std::unique_ptr<QQuickTextureFactory> texture(response->errorString().isEmpty() ? response->textureFactory() : nullptr);
        const QImage image = texture ? texture->image() : QImage();
        response->deleteLater();
        if (self && image.isNull())
            self->finish(source, ArtColors(), 0);
        else if (self)
            analyseInBackground(self, source, [image] { return image; });
    });
}

void ArtPalette::startFetch(const QString &source)
{
    const QUrl url(source);
    if (url.scheme().compare(QLatin1String("image"), Qt::CaseInsensitive) == 0) {
        startImage(source, url);
        return;
    }
    const RuyaKit::ArtFetcher fetcher = RuyaKit::Hooks::artFetchers().value(url.scheme().toLower());
    if (!fetcher) {
        finish(source, ArtColors(), 0);   // no host reads this scheme: empty art, and nothing to warn about
        return;
    }
    // Lives while the picture is wanted: the fetcher parents its request to it, and this palette's end ends it.
    auto *context = new QObject(this);
    QPointer<QObject> contextGuard(context);
    QPointer<ArtPalette> self(this);
    auto answered = std::make_shared<std::atomic_bool>(false);
    // `done` may run on any thread, more than once and after this palette is gone: the first answer is taken
    // to the GUI thread (through the application object, never through `self`), and only there are the
    // QPointers looked at.
    auto done = [self, contextGuard, source, answered](QByteArray bytes) {
        if (answered->exchange(true) || !qApp)
            return;
        QMetaObject::invokeMethod(qApp, [self, contextGuard, source, bytes] {
            if (contextGuard)
                contextGuard->deleteLater();
            if (self)
                self->fetched(source, bytes);
        }, Qt::QueuedConnection);
    };
    fetcher(m_engine, url, context, done);
}

void ArtPalette::fetched(const QString &source, const QByteArray &bytes)
{
    if (bytes.isEmpty() || bytes.size() > MaxArtBytes) {
        finish(source, ArtColors(), 0);   // a failed fetch, or more than any picture needs: unreadable
        return;
    }
    analyseInBackground(QPointer<ArtPalette>(this), source, [bytes] { return decodeBytes(bytes); });
}
