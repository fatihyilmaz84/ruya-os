#pragma once

#include "RuyaKitGlobal.h"

#include <QObject>
#include <QQmlEngine>
#include <QString>

#include <functional>

// What RuyaKit's tokens follow (ADR-015 A2.3): the colour theme, the effects tier, the UI size, reduced
// motion, the safe area and the UI language. `Theme.qml` reads them here, never from a host's own
// settings, so the same QML runs in the shell and in an app.
//
// Each QML engine gets one instance from `create()`: the host's provider when the host registered one
// with `RuyaKit::setThemeProvider()` before the first engine reads it, else this class with the defaults
// below (an app's offscreen tests). A provider is a subclass whose values its host keeps current through
// the setters; the shell's is `ShellThemeSource` (shell/src/kithost), over DeviceSettings and Display, an
// app's is the app host's `UiThemeSource` (shell/kit/apphost, over ui.json; RuyaAppHost::install()).
//
// Read-only for QML and app code (RUY-1469): only the provider, a subclass, changes them through the
// protected setters; a host changes its own settings (the shell: DeviceSettings), never these directly.
// A test drives the tokens through a test provider (shell/kit/tests/tst_ruyakit_hooks.cpp).
//
// The setters clamp what they are given (ADR-015 A3.2, RUY-1783), whoever the provider is: a value
// outside its range falls back to the default below (an empty or over-long theme, a language that is not 1-35
// letters, digits and '-', a tier that is not one of the three, a uiScale that is not a finite number above 0
// and at most 4, a safeArea that is not a number; the bounds are RuyaKit::UiJson's, the one rule the schema
// states too, RUY-1803), and a safeArea outside 0 - MaxSafeArea is clamped into it. A theme key Themes.qml does not know is kept here
// and shown as the default theme by Themes.byKey (the one list of keys).
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT ThemeSource : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // A key of Themes.qml ("dreamglass", ...); an unknown key shows the default theme.
    Q_PROPERTY(QString theme READ theme NOTIFY themeChanged)
    // The effects quality tier: "high" | "balanced" | "performance".
    Q_PROPERTY(QString tier READ tier NOTIFY tierChanged)
    // A factor on the 1080p unit (1 = as designed).
    Q_PROPERTY(qreal uiScale READ uiScale NOTIFY uiScaleChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY reducedMotionChanged)
    // The overscan-safe margin as a fraction of the screen, 0.0 - 0.10.
    Q_PROPERTY(qreal safeArea READ safeArea NOTIFY safeAreaChanged)
    // The UI language ("en", "tr"): CapsText upper-cases in it.
    Q_PROPERTY(QString language READ language NOTIFY languageChanged)

public:
    // Called once per QML engine, on the engine's thread; the engine owns what it returns.
    using Provider = std::function<ThemeSource *(QQmlEngine *)>;

    // Asks the provider registered with RuyaKit::setThemeProvider() (the one door), else the defaults.
    static ThemeSource *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    // The largest safe area, a fraction of the screen (the shell's overscan setting has the same bound).
    static constexpr qreal MaxSafeArea = 0.10;
    // Whether `tier` is one of the effects tiers ("high", "balanced", "performance").
    static bool isTier(const QString &tier);

    QString theme() const { return m_theme; }
    QString tier() const { return m_tier; }
    qreal uiScale() const { return m_uiScale; }
    bool reducedMotion() const { return m_reducedMotion; }
    qreal safeArea() const { return m_safeArea; }
    QString language() const { return m_language; }

signals:
    void themeChanged();
    void tierChanged();
    void uiScaleChanged();
    void reducedMotionChanged();
    void safeAreaChanged();
    void languageChanged();

protected:
    // Protected on purpose: a default-constructible singleton would be built by QML directly and
    // `create()`, so the host's provider, would never run (QQmlPrivate::singletonConstructionMode).
    explicit ThemeSource(QObject *parent = nullptr);

    // The provider's: it keeps the values current with its host. Each clamps its value (above).
    void setTheme(const QString &theme);
    void setTier(const QString &tier);
    void setUiScale(qreal scale);
    void setReducedMotion(bool reduced);
    void setSafeArea(qreal fraction);
    void setLanguage(const QString &language);

private:
    // The defaults are ThemeSource.cpp's (one table, which the setters fall back to).
    QString m_theme;
    QString m_tier;
    qreal m_uiScale;
    bool m_reducedMotion = false;
    qreal m_safeArea;
    QString m_language;
};
