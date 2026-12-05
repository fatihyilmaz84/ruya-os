// RuyaKit's host hooks (ADR-015 A2.3, RUY-1469): this executable links the shared kit library and, as a
// host does, registers a provider for each adapter singleton (ThemeSource, Sfx, InputSource) before the
// first engine. The providers are test subclasses whose values the QML test sets through `hooks`;
// QML itself cannot write the adapters (read-only for app code).

#include "RuyaKit.h"

#include <QMetaEnum>
#include <QObject>
#include <QQmlContext>
#include <QQmlEngine>
#include <QStringList>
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

private:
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
    }
};

QUICK_TEST_MAIN_WITH_SETUP(ruyakit_hooks, Setup)

#include "tst_ruyakit_hooks.moc"
