#include "ShellThemeSource.h"

#include "DeviceSettings.h"
#include "Display.h"
#include "RuyaKit.h"

ShellThemeSource::ShellThemeSource(DeviceSettings *settings, DisplayControl *display, QObject *parent)
    : ThemeSource(parent)
{
    if (settings) {
        auto theme = [this, settings] { setTheme(settings->theme()); };
        auto tier = [this, settings] { setTier(settings->effectsQuality()); };
        auto reduced = [this, settings] { setReducedMotion(settings->reducedMotion()); };
        auto safeArea = [this, settings] { setSafeArea(settings->overscan()); };
        auto language = [this, settings] { setLanguage(settings->language()); };
        theme(); tier(); reduced(); safeArea(); language();
        connect(settings, &DeviceSettings::themeChanged, this, theme);
        connect(settings, &DeviceSettings::effectsQualityChanged, this, tier);
        connect(settings, &DeviceSettings::reducedMotionChanged, this, reduced);
        connect(settings, &DeviceSettings::overscanChanged, this, safeArea);
        connect(settings, &DeviceSettings::languageChanged, this, language);
    }
    if (display) {
        auto scale = [this, display] { setUiScale(display->uiScaleFactor()); };
        scale();
        connect(display, &DisplayControl::uiScaleChanged, this, scale);
    }
}

void ShellThemeSource::install()
{
    RuyaKit::setThemeProvider([](QQmlEngine *engine) -> ThemeSource * {
        return new ShellThemeSource(engine->singletonInstance<DeviceSettings *>("RuyaShell", "DeviceSettings"),
                                    engine->singletonInstance<DisplayControl *>("RuyaShell", "Display"));
    });
}
