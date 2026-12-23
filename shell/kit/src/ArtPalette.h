#pragma once

#include <QColor>
#include <QHash>
#include <QImage>
#include <QObject>
#include <QQmlEngine>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantMap>
#include <QVector>

// The colours of a card's picture (T-281, 04 §3.8): one or two representative colours per picture,
// worked out once when the picture is first asked for, off the GUI thread, and cached by source.
// The card's glow (a Hue-style shadow in the colours of its art) reads them; nothing here runs per
// frame.
//
// The sampler shrinks the picture to at most 32 x 32 pixels, buckets the pixels by hue weighted by
// saturation squared times value (so dark and washed-out pixels count for little), takes the
// strongest hue (smoothed over its two neighbours) as the primary colour and the strongest hue at
// least 90 degrees away as the secondary one (the primary again when there is none worth showing).
// Both are then conditioned: lightness in [MinLightness, MaxLightness] and saturation in
// [MinSaturation, MaxSaturation], so a pale pastel and a neon picture give glows of the same weight.
// A picture without a dominant hue (white, grey, black) gives a neutral grey. `strength` (0.2 to 1)
// is how loudly the glow should speak: a very dark picture gives a faint one, a neutral one is
// capped at NeutralStrengthMax.
//
// The same pass keeps the light of the sample (RUY-1117, 04 §5.5): the WCAG relative luminance (linearised sRGB,
// transparent pixels over black) of each of the sample's pixels, `lumWidth` x `lumHeight`, row by row. The top bar's
// ink (RUY-1136) reads from it what is on screen behind each of its items (`band`): the picture is drawn as a centred
// PreserveAspectCrop, so an item's box is looked up in what the crop for the view's aspect leaves visible.
struct ArtColors
{
    bool ok = false;
    QColor primary;
    QColor secondary;
    qreal strength = 0;
    bool neutral = false;
    QVector<float> lum;     // lumWidth x lumHeight, row by row
    int lumWidth = 0;
    int lumHeight = 0;
};

// The light of a part of a picture: the BandQuantile (`high`) and 1 - BandQuantile (`low`) relative luminance, and the middle one
// (`mid`: what most of it is).
struct ArtBand
{
    qreal high = 0;
    qreal low = 0;
    qreal mid = 0;
};

class ArtPalette : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // How many pictures have been decoded and analysed (a picture asked for twice counts once), and
    // the time the last analysis took in microseconds (decoding excluded): tests and the Outcome
    // use them to show the sampler runs once per picture and costs next to nothing.
    Q_PROPERTY(int analysed READ analysed NOTIFY sampled)
    Q_PROPERTY(qint64 lastAnalyseUs READ lastAnalyseUs NOTIFY sampled)
    // How many pictures are being read, fetched or analysed now (RUY-1480): 0 once every picture asked for
    // is known or known to be unreadable, which a test waits for before it looks at an empty answer.
    Q_PROPERTY(int pending READ pending NOTIFY pendingChanged)

public:
    static constexpr qreal MinLightness = 0.40;
    static constexpr qreal MaxLightness = 0.60;
    static constexpr qreal MinSaturation = 0.35;
    static constexpr qreal MaxSaturation = 0.90;
    static constexpr qreal MinStrength = 0.20;
    static constexpr qreal NeutralStrengthMax = 0.60;
    static constexpr int SampleSize = 32;
    // A band's `high` is this quantile of its luminances, its `low` 1 - this: a bright patch behind the clock or
    // the nav counts, a few stray pixels do not.
    static constexpr qreal BandQuantile = 0.98;
    // A sample column or row the item's box touches by more than this share of the view's width (one glyph of the clock,
    // about 19 px at 1080p) is under it too: an item over a patch's edge is busy as a whole (RUY-1159).
    static constexpr qreal GlyphShare = 0.01;
    static constexpr int CacheLimit = 256;          // pictures remembered; the cache starts over beyond this
    // The most bytes a host's art fetcher may deliver for one picture (RuyaKit::setArtFetcher); more is
    // refused, as unreadable. The decode itself refuses a picture over 100 megapixels.
    static constexpr qint64 MaxArtBytes = 8LL * 1024 * 1024;

    // No default for `engine` on purpose: QML builds a default-constructible singleton with that
    // constructor and never calls create(), and the palette then had no engine to hand its fetchers
    // (RUY-1480: the http path had read nothing since T-281).
    explicit ArtPalette(QQmlEngine *engine, QObject *parent = nullptr);
    ~ArtPalette() override;

    // The engine's instance, with the engine (the fetchers' first argument).
    static ArtPalette *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    // The pure part, used by the worker and the tests: the colours of an image.
    static ArtColors analyse(const QImage &image);
    // The pure part of bandOf: the light of `colors`' sample as drawn into a view of `viewAspect` (width / height) with a
    // centred PreserveAspectCrop (0 or less: the whole picture is shown, no crop), under the box `from`..`to` across and
    // `top`..`bottom` down (fractions of the view's width and height; RUY-1136, RUY-2076): the sample columns and rows
    // whose centres lie in it and any it touches by more than GlyphShare (RUY-1159), at least the one under its middle
    // (one is about 60 px of a 1080p screen: touched by less, it is mostly the neighbour's art).
    static ArtBand band(const ArtColors &colors, qreal viewAspect, qreal from = 0, qreal to = 1, qreal top = 0, qreal bottom = 1);

    int analysed() const { return m_analysed; }
    qint64 lastAnalyseUs() const { return m_lastUs; }
    int pending() const { return int(m_pending.size()); }

    // The colours of the picture at `source` (as AppArt's `picture`): { color, secondary, strength,
    // neutral } once known, else an empty map, and the picture is loaded and analysed in the background;
    // `sampled(source)` follows. A local source (a path starting with "/" or ":", a drive path "C:/...",
    // file: or qrc:) is read here; an image: one comes from the engine's asynchronous image provider of its name
    // (RuyaPlatform's box art, RUY-1800); any other comes from the host's fetcher for its scheme
    // (RuyaKit::setArtFetcher: the shell's for http and https). A picture that cannot be read, or whose
    // scheme has no fetcher, stays empty for good (the card keeps its placeholder colour) and emits nothing.
    Q_INVOKABLE QVariantMap colorsOf(const QString &source);

    // The light of the picture as drawn into a view of `viewAspect` (RUY-1117, see `band`), under the box `from`..`to`
    // across and `top`..`bottom` down (fractions of the view; all of it by default):
    // { ok: true, high, low } (relative luminances 0..1) once known, else an empty map, loaded and analysed like
    // colorsOf (the same decode, the same cache, the same `sampled(source)`). An unreadable picture stays empty.
    Q_INVOKABLE QVariantMap bandOf(const QString &source, qreal viewAspect, qreal from = 0, qreal to = 1,
                                   qreal top = 0, qreal bottom = 1);

    // The worker's result, on the GUI thread (called by the worker's queued hand-over; not for callers).
    static void deliver(ArtPalette *self, const QString &source, const ArtColors &colors, qint64 us)
    {
        self->finish(source, colors, us);
    }

signals:
    // The colours of `source` are known (a later colorsOf returns them).
    void sampled(const QString &source);
    void pendingChanged();

private:
    // The known result for `source`, or nullptr while it is unknown (and then its analysis is started).
    const ArtColors *lookup(const QString &source);
    void finish(const QString &source, const ArtColors &colors, qint64 us);
    void startFile(const QString &source);
    void startImage(const QString &source, const QUrl &url);
    void startFetch(const QString &source);
    // A fetcher's answer, on the GUI thread.
    void fetched(const QString &source, const QByteArray &bytes);

    QQmlEngine *m_engine = nullptr;
    QHash<QString, ArtColors> m_done;     // ok == false: unreadable
    QSet<QString> m_pending;
    int m_analysed = 0;
    qint64 m_lastUs = 0;
};
