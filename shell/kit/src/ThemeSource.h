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
// below (an app's offscreen tests, until the app-side provider over ui.json exists, Kit-3). A provider is
// a subclass whose values its host keeps current through the setters; the shell's is
// `ShellThemeSource` (shell/src/settings), over DeviceSettings and Display.
//
// The properties are writable from QML so a test can drive the tokens; a host changes its own settings
// (the shell: DeviceSettings), never these directly.
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT ThemeSource : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // A key of Themes.qml ("dreamglass", ...); an unknown key shows the default theme.
    Q_PROPERTY(QString theme READ theme WRITE setTheme NOTIFY themeChanged)
    // The effects quality tier: "high" | "balanced" | "performance".
    Q_PROPERTY(QString tier READ tier WRITE setTier NOTIFY tierChanged)
    // A factor on the 1080p unit (1 = as designed).
    Q_PROPERTY(qreal uiScale READ uiScale WRITE setUiScale NOTIFY uiScaleChanged)
    Q_PROPERTY(bool reducedMotion READ reducedMotion WRITE setReducedMotion NOTIFY reducedMotionChanged)
    // The overscan-safe margin as a fraction of the screen, 0.0 - 0.10.
    Q_PROPERTY(qreal safeArea READ safeArea WRITE setSafeArea NOTIFY safeAreaChanged)
    // The UI language ("en", "tr"): CapsText upper-cases in it.
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)

public:
    // Called once per QML engine, on the engine's thread; the engine owns what it returns.
    using Provider = std::function<ThemeSource *(QQmlEngine *)>;

    static ThemeSource *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);
    // RuyaKit::setThemeProvider() is the public door; this is where it is kept.
    static void setProvider(Provider provider);

    QString theme() const { return m_theme; }
    QString tier() const { return m_tier; }
    qreal uiScale() const { return m_uiScale; }
    bool reducedMotion() const { return m_reducedMotion; }
    qreal safeArea() const { return m_safeArea; }
    QString language() const { return m_language; }

    void setTheme(const QString &theme);
    void setTier(const QString &tier);
    void setUiScale(qreal scale);
    void setReducedMotion(bool reduced);
    void setSafeArea(qreal fraction);
    void setLanguage(const QString &language);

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

private:
    QString m_theme = QStringLiteral("dreamglass");
    QString m_tier = QStringLiteral("high");
    qreal m_uiScale = 1.0;
    bool m_reducedMotion = false;
    qreal m_safeArea = 0.05;
    QString m_language = QStringLiteral("en");
};
