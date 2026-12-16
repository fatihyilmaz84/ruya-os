#include "ThemeSource.h"

#include "HostHooks_p.h"
#include "UiJson.h"

#include <algorithm>
#include <cmath>

namespace {

// The defaults: what an engine without a host shows, and what a setter falls back to.
QString defaultTheme() { return QStringLiteral("dreamglass"); }   // Themes.defaultKey
QString defaultTier() { return QStringLiteral("high"); }
QString defaultLanguage() { return QStringLiteral("en"); }
constexpr qreal DefaultUiScale = 1.0;
constexpr qreal DefaultSafeArea = 0.05;

}

ThemeSource::ThemeSource(QObject *parent)
    : QObject(parent)
    , m_theme(defaultTheme())
    , m_tier(defaultTier())
    , m_uiScale(DefaultUiScale)
    , m_safeArea(DefaultSafeArea)
    , m_language(defaultLanguage())
{
}

ThemeSource *ThemeSource::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    return RuyaKit::Hooks::create<ThemeSource>(qmlEngine, "theme", [] { return new ThemeSource; });
}

bool ThemeSource::isTier(const QString &tier)
{
    return tier == QLatin1String("high") || tier == QLatin1String("balanced") || tier == QLatin1String("performance");
}

void ThemeSource::setTheme(const QString &theme)
{
    const QString value = RuyaKit::UiJson::validTheme(theme) ? theme : defaultTheme();
    if (value == m_theme)
        return;
    m_theme = value;
    emit themeChanged();
}

void ThemeSource::setTier(const QString &tier)
{
    const QString value = isTier(tier) ? tier : defaultTier();
    if (value == m_tier)
        return;
    m_tier = value;
    emit tierChanged();
}

void ThemeSource::setUiScale(qreal scale)
{
    const qreal value = std::isfinite(scale) && scale > 0.0 && scale <= RuyaKit::UiJson::MaxUiScale ? scale : DefaultUiScale;
    if (qFuzzyCompare(value, m_uiScale))
        return;
    m_uiScale = value;
    emit uiScaleChanged();
}

void ThemeSource::setReducedMotion(bool reduced)
{
    if (reduced == m_reducedMotion)
        return;
    m_reducedMotion = reduced;
    emit reducedMotionChanged();
}

void ThemeSource::setSafeArea(qreal fraction)
{
    const qreal value = std::isnan(fraction) ? DefaultSafeArea : std::clamp(fraction, 0.0, MaxSafeArea);
    if (qFuzzyCompare(value + 1.0, m_safeArea + 1.0))   // + 1: qFuzzyCompare cannot compare with 0
        return;
    m_safeArea = value;
    emit safeAreaChanged();
}

void ThemeSource::setLanguage(const QString &language)
{
    const QString value = RuyaKit::UiJson::validLanguage(language) ? language : defaultLanguage();
    if (value == m_language)
        return;
    m_language = value;
    emit languageChanged();
}
