#include "ThemeSource.h"

namespace {
// One per process: the host registers it before its first engine (RuyaKit::setThemeProvider).
ThemeSource::Provider &provider()
{
    static ThemeSource::Provider p;
    return p;
}
}

ThemeSource::ThemeSource(QObject *parent)
    : QObject(parent)
{
}

ThemeSource *ThemeSource::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    if (provider()) {
        if (ThemeSource *source = provider()(qmlEngine))
            return source;
        qWarning("RuyaKit: the theme provider returned nothing; using the defaults");
    }
    return new ThemeSource;
}

void ThemeSource::setProvider(Provider p)
{
    provider() = std::move(p);
}

void ThemeSource::setTheme(const QString &theme)
{
    if (theme == m_theme)
        return;
    m_theme = theme;
    emit themeChanged();
}

void ThemeSource::setTier(const QString &tier)
{
    if (tier == m_tier)
        return;
    m_tier = tier;
    emit tierChanged();
}

void ThemeSource::setUiScale(qreal scale)
{
    if (qFuzzyCompare(scale, m_uiScale))
        return;
    m_uiScale = scale;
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
    if (qFuzzyCompare(fraction + 1.0, m_safeArea + 1.0))   // + 1: qFuzzyCompare cannot compare with 0
        return;
    m_safeArea = fraction;
    emit safeAreaChanged();
}

void ThemeSource::setLanguage(const QString &language)
{
    if (language == m_language)
        return;
    m_language = language;
    emit languageChanged();
}
