#include "ThemeHooks.h"

#include <QQmlEngine>

ThemeHooks::ThemeHooks(QQmlEngine *engine)
    : QObject(engine)
    , m_engine(engine)
{
}

ThemeSource *ThemeHooks::provide(QQmlEngine *)
{
    return new TestThemeSource;
}

TestThemeSource *ThemeHooks::theme() const
{
    return qobject_cast<TestThemeSource *>(m_engine->singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource"));
}

void ThemeHooks::setTheme(const QString &v) { theme()->setTheme(v); }
void ThemeHooks::setTier(const QString &v) { theme()->setTier(v); }
void ThemeHooks::setUiScale(qreal v) { theme()->setUiScale(v); }
void ThemeHooks::setReducedMotion(bool v) { theme()->setReducedMotion(v); }
void ThemeHooks::setSafeArea(qreal v) { theme()->setSafeArea(v); }
void ThemeHooks::setLanguage(const QString &v) { theme()->setLanguage(v); }
