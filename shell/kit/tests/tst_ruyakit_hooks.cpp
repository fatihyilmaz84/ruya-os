// RuyaKit's host hooks (ADR-015 A2.3, RUY-1469): this executable links the shared kit library and, as a
// host does, registers a provider for each adapter singleton (ThemeSource, Sfx, InputSource) before the
// first engine. The providers are test subclasses whose values the QML test sets through `hooks`;
// QML itself cannot write the adapters (read-only for app code). RUY-1480: the art fetchers (ADR-015
// A3.4): `hooks` registers a fetcher for the test scheme `ruyatest` that answers from a worker thread, and
// writes the local pictures; no fetcher is registered for http here. RUY-1568: it sets up as an app's test
// runner does: RuyaKitTestSupport's `windowGuard`, and a LanguageLoader that follows ThemeSource.language with
// the test's own host catalogue (tests/i18n/kittest_<lang>.ts) beside the kit's.

#include "ArtPalette.h"
#include "RuyaKit.h"
#include "WindowGuard.h"

#include <QBuffer>
#include <QColor>
#include <QCoreApplication>
#include <QDir>
#include <QGuiApplication>
#include <QImage>
#include <QMetaEnum>
#include <QObject>
#include <QPointer>
#include <QQmlContext>
#include <QQmlEngine>
#include <QStringList>
#include <QTemporaryDir>
#include <QThread>
#include <QThreadPool>
#include <QtQuickTest>

// A provider's subclasses: the setters a host's provider calls, public here for the test.
class TestThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    TestThemeSource() = default;
    using ThemeSource::setLanguage;
    using ThemeSource::setReducedMotion;
    using ThemeSource::setSafeArea;
    using ThemeSource::setTheme;
    using ThemeSource::setTier;
    using ThemeSource::setUiScale;
};

class TestInputSource : public InputSource
{
    Q_OBJECT

public:
    TestInputSource() = default;
    using InputSource::setActiveFamily;
    using InputSource::setConfirmButton;
};

// The test sound sink: records each cue by its name in Sfx::Cue ("Select", "ToggleOn", ...).
class TestSfx : public Sfx
{
    Q_OBJECT

public:
    TestSfx() = default;
    QStringList cues;

protected:
    void play(Cue cue) override { cues << QString::fromLatin1(QMetaEnum::fromType<Sfx::Cue>().valueToKey(int(cue))); }
};

// What the QML test reaches as `hooks`: the engine's adapter instances, each asked for (so created) on
// first use, as the provider's subclass.
class Hooks : public QObject
{
    Q_OBJECT

public:
    explicit Hooks(QQmlEngine *engine)
        : QObject(engine)
        , m_engine(engine)
    {
    }
    // The fetcher captures this object: it ends with it.
    ~Hooks() override { RuyaKit::setArtFetcher(QStringLiteral("ruyatest"), {}); }

    // Whether each adapter the engine resolves is this test's provider's (not the kit's default).
    Q_INVOKABLE bool providersRan() const { return theme() && sfx() && input(); }

    // The cues the sink received, oldest first.
    Q_INVOKABLE QStringList cues() const { return sfx()->cues; }
    Q_INVOKABLE void clearCues() { sfx()->cues.clear(); }

    Q_INVOKABLE void setTheme(const QString &v) { theme()->setTheme(v); }
    Q_INVOKABLE void setTier(const QString &v) { theme()->setTier(v); }
    Q_INVOKABLE void setUiScale(qreal v) { theme()->setUiScale(v); }
    Q_INVOKABLE void setReducedMotion(bool v) { theme()->setReducedMotion(v); }
    Q_INVOKABLE void setSafeArea(qreal v) { theme()->setSafeArea(v); }
    Q_INVOKABLE void setLanguage(const QString &v) { theme()->setLanguage(v); }
    Q_INVOKABLE void setActiveFamily(const QString &v) { input()->setActiveFamily(v); }
    Q_INVOKABLE void setConfirmButton(const QString &v) { input()->setConfirmButton(v); }

    // The `ruyatest` fetcher (RUY-1480): `answer` says what it delivers, from a worker thread: "red" or
    // "blue" (a PNG of that colour), "empty", "oversize" (a red PNG padded past ArtPalette::MaxArtBytes),
    // "twice" (red, then blue). "" removes the scheme. useArtFetcher removes the earlier one first (no
    // warning); replaceArtFetcher registers over it, as a second host would.
    Q_INVOKABLE void useArtFetcher(const QString &answer)
    {
        RuyaKit::setArtFetcher(QStringLiteral("ruyatest"), {});
        replaceArtFetcher(answer);
    }
    Q_INVOKABLE void replaceArtFetcher(const QString &answer)
    {
        if (answer.isEmpty()) {
            RuyaKit::setArtFetcher(QStringLiteral("ruyatest"), {});
            return;
        }
        RuyaKit::setArtFetcher(QStringLiteral("ruyatest"),
                               [this, answer](QQmlEngine *engine, const QUrl &url, QObject *context,
                                              std::function<void(QByteArray)> done) {
            ++m_fetches;
            m_lastFetch = url.toString();
            m_fetchContract = engine == m_engine && context && QThread::currentThread() == qApp->thread();
            QPointer<Hooks> self(this);
            QThreadPool::globalInstance()->start([answer, done, self] {
                if (answer == QLatin1String("twice")) {
                    done(pngOf(Qt::red));
                    done(pngOf(Qt::blue));
                } else if (answer == QLatin1String("empty")) {
                    done(QByteArray());
                } else if (answer == QLatin1String("oversize")) {
                    QByteArray bytes = pngOf(Qt::red);
                    bytes.append(QByteArray(int(ArtPalette::MaxArtBytes) + 1 - bytes.size(), '#'));
                    done(bytes);
                } else {
                    done(pngOf(QColor(answer)));
                }
                QMetaObject::invokeMethod(qApp, [self] {
                    if (self)
                        ++self->m_answersDelivered;
                }, Qt::QueuedConnection);
            });
        });
    }
    // Registers a fetcher that answers nothing for `scheme` (the kit refuses a local one).
    Q_INVOKABLE void setArtFetcherFor(const QString &scheme)
    {
        RuyaKit::setArtFetcher(scheme, [](QQmlEngine *, const QUrl &, QObject *, std::function<void(QByteArray)> done) {
            done(QByteArray());
        });
    }

    // Delivers the result of every analysis the kit has started: waits for the worker threads, then
    // hands what they posted to the GUI thread (after answersDelivered() moved, an answer the kit took has
    // started its analysis, and this lands it).
    Q_INVOKABLE void drainWorkers()
    {
        QThreadPool::globalInstance()->waitForDone();
        QCoreApplication::processEvents();
    }
    // How many of the fetcher's answers have reached the GUI thread: the worker posts a mark after its
    // last `done`, so the kit's own hand-over of each answer is in the queue before it, and done when it
    // moves.
    Q_INVOKABLE int answersDelivered() const { return m_answersDelivered; }

    // How often the fetcher ran, the URL it was last given, and whether that call kept the contract (this
    // engine, a context, the GUI thread).
    Q_INVOKABLE int fetches() const { return m_fetches; }
    Q_INVOKABLE QString lastFetch() const { return m_lastFetch; }
    Q_INVOKABLE bool fetchContractKept() const { return m_fetchContract; }

    // A red PNG on disk: its path as given (a drive path "C:/..." on Windows, "/..." elsewhere).
    Q_INVOKABLE QString localPicture(const QString &name)
    {
        const QString path = m_dir.filePath(name + QStringLiteral(".png"));
        QImage image(64, 36, QImage::Format_RGB32);
        image.fill(Qt::red);
        image.save(path);
        return QDir::fromNativeSeparators(path);
    }

private:
    static QByteArray pngOf(const QColor &colour)
    {
        QImage image(64, 36, QImage::Format_RGB32);
        image.fill(colour);
        QByteArray bytes;
        QBuffer buffer(&bytes);
        buffer.open(QIODevice::WriteOnly);
        image.save(&buffer, "PNG");
        return bytes;
    }

    TestThemeSource *theme() const
    {
        return qobject_cast<TestThemeSource *>(m_engine->singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource"));
    }
    TestInputSource *input() const
    {
        return qobject_cast<TestInputSource *>(m_engine->singletonInstance<InputSource *>("RuyaKit", "InputSource"));
    }
    TestSfx *sfx() const { return qobject_cast<TestSfx *>(m_engine->singletonInstance<Sfx *>("RuyaKit", "Sfx")); }

    QQmlEngine *m_engine;
    QTemporaryDir m_dir;
    int m_fetches = 0;
    int m_answersDelivered = 0;
    QString m_lastFetch;
    bool m_fetchContract = false;
};

class Setup : public QObject
{
    Q_OBJECT

public slots:
    void qmlEngineAvailable(QQmlEngine *engine)
    {
        // A host registers its providers once, before its first engine (as the shell's ShellKit::install()).
        static bool registered = false;
        if (!registered) {
            registered = true;
            RuyaKit::setThemeProvider([](QQmlEngine *) -> ThemeSource * { return new TestThemeSource; });
            RuyaKit::setSoundProvider([](QQmlEngine *) -> Sfx * { return new TestSfx; });
            RuyaKit::setInputProvider([](QQmlEngine *) -> InputSource * { return new TestInputSource; });
        }
        engine->addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        engine->rootContext()->setContextProperty(QStringLiteral("hooks"), new Hooks(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("windowGuard"), new WindowGuard(engine));
        // The UI language follows the engine's ThemeSource (the test provider's, set through `hooks`).
        auto *language = new LanguageLoader(QStringLiteral("kittest"), engine);
        language->follow(engine);
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyakit_hooks, Setup)

#include "tst_ruyakit_hooks.moc"
