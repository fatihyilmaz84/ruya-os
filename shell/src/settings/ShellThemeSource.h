#pragma once

#include "ThemeSource.h"

class DeviceSettings;
class DisplayControl;

// The shell's provider of RuyaKit's ThemeSource (ADR-015 A2): it follows the engine's DeviceSettings
// (theme, effects tier, reduced motion, overscan, language) and Display (the UI size), so Theme.qml
// changes live with the shell's settings. Not a QML type: the kit's ThemeSource singleton is.
class ShellThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    ShellThemeSource(DeviceSettings *settings, DisplayControl *display, QObject *parent = nullptr);

    // The one place the shell registers it (main.cpp and the test host call it before their engines).
    static void install();
};
