#pragma once

#include "ThemeSource.h"

#include <QObject>

class QQmlEngine;

// RuyaKitTestSupport's theme hooks (RUY-1585): the one test provider for ThemeSource and the `hooks` object
// that sets its values. QML cannot write the adapter (read-only for app code, RUY-1469); a test runner
// registers `ThemeHooks::provide` with RuyaKit::setThemeProvider() before its first engine and installs
// `new ThemeHooks(engine)` (or a subclass that adds its own hooks) as the context property `hooks`, so a
// test can switch the UI language, theme, tier, scale, motion and safe area as the host's ui.json will.
// Not part of the runtime kit: only test executables link it.

// The provider's subclass: the setters a host's provider calls, public here for the test.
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

class ThemeHooks : public QObject
{
    Q_OBJECT

public:
    explicit ThemeHooks(QQmlEngine *engine);

    // For RuyaKit::setThemeProvider(): a TestThemeSource.
    static ThemeSource *provide(QQmlEngine *engine);

    // Whether the engine's ThemeSource is this test provider's (not the kit's default).
    Q_INVOKABLE bool themeProviderRan() const { return theme() != nullptr; }

    Q_INVOKABLE void setTheme(const QString &v);
    Q_INVOKABLE void setTier(const QString &v);
    Q_INVOKABLE void setUiScale(qreal v);
    Q_INVOKABLE void setReducedMotion(bool v);
    Q_INVOKABLE void setSafeArea(qreal v);
    Q_INVOKABLE void setLanguage(const QString &v);

protected:
    QQmlEngine *engine() const { return m_engine; }
    // The engine's ThemeSource as the test provider's, asked for (so created) on first use; null when
    // another provider made it.
    TestThemeSource *theme() const;

private:
    QQmlEngine *m_engine;
};
