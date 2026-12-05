#pragma once

#include "InputSource.h"
#include "Sfx.h"
#include "ThemeSource.h"

#include <QPointer>

class DeviceSettings;
class DisplayControl;
class Input;

// The shell as RuyaKit's host (ADR-015 A2): the providers behind the kit's three adapter singletons.
// None is a QML type: the kit's ThemeSource, Sfx and InputSource are.
namespace ShellKit {

// Registers the three providers below with RuyaKit. The one place the shell does it: main.cpp and the
// test host call it once, before their first engine.
void install();

}

// ThemeSource from the engine's DeviceSettings (theme, effects tier, reduced motion, overscan, language)
// and Display (the UI size), so Theme.qml changes live with the shell's settings.
class ShellThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    ShellThemeSource(DeviceSettings *settings, DisplayControl *display, QObject *parent = nullptr);
};

// Sfx's sink: each cue goes to the engine's SoundPlayer (shell/qml/SoundPlayer.qml: gain, ducking, the
// sound themes), looked up on the first cue. Shell QML plays a cue through the kit's Sfx too, so there
// is one way to play one.
class ShellSfx : public Sfx
{
    Q_OBJECT

public:
    explicit ShellSfx(QQmlEngine *engine, QObject *parent = nullptr);

protected:
    void play(Cue cue) override;

private:
    QQmlEngine *m_engine;   // owns this singleton, so it outlives it
    QPointer<QObject> m_player;
};

// InputSource from the engine's Input: the family of the last press and the Confirm button.
class ShellInputSource : public InputSource
{
    Q_OBJECT

public:
    explicit ShellInputSource(Input *input, QObject *parent = nullptr);
};
