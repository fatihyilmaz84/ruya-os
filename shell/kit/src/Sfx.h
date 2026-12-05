#pragma once

#include "RuyaKitGlobal.h"

#include <QObject>
#include <QQmlEngine>

#include <functional>

// The UI sound cues of RuyaKit's components (ADR-015 A2, 02 §5): a control calls `Sfx.select()` on
// Accept, `Sfx.navigate()` on a focus move, `Sfx.back()` on Back, and so on. The kit plays nothing
// itself: each cue goes to `play()`, which the host's sink (a subclass) overrides. Without a sink (an
// app's offscreen tests, until the app-side sink exists, Kit-3) every cue is silent and harmless.
//
// Each QML engine gets one instance from `create()`: the host's subclass when the host registered a
// provider with `RuyaKit::setSoundProvider()` before the first engine reads it, else this class. The
// shell's sink is `ShellSfx` (shell/src/kithost), which forwards each cue to its SoundPlayer (gain,
// ducking, the sound themes).
//
// Experimental (ADR-022): RuyaKit's API level is 0.x until the runtime extension ships (Kit-3).
class RUYAKIT_EXPORT Sfx : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    // The cues a sink plays (02 §5): one per verb below; toggled() picks ToggleOn or ToggleOff.
    enum class Cue { Navigate, Select, Back, Error, Open, Close, Page, Warning, Notification, Volume, ToggleOn, ToggleOff };
    Q_ENUM(Cue)

    // Called once per QML engine, on the engine's thread; the engine owns what it returns.
    using Provider = std::function<Sfx *(QQmlEngine *)>;

    // Asks the provider registered with RuyaKit::setSoundProvider(), else the silent default.
    static Sfx *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    Q_INVOKABLE void navigate() { play(Cue::Navigate); }        // focus moves
    Q_INVOKABLE void select() { play(Cue::Select); }            // Accept
    Q_INVOKABLE void back() { play(Cue::Back); }                // Back
    Q_INVOKABLE void error() { play(Cue::Error); }              // refused, wrong PIN
    Q_INVOKABLE void open() { play(Cue::Open); }                // an overlay opens
    Q_INVOKABLE void close() { play(Cue::Close); }              // an overlay closes
    Q_INVOKABLE void page() { play(Cue::Page); }                // a page changes
    Q_INVOKABLE void warning() { play(Cue::Warning); }          // a sticky or warning toast
    Q_INVOKABLE void notification() { play(Cue::Notification); }   // a toast
    Q_INVOKABLE void volume() { play(Cue::Volume); }            // the volume OSD
    // A switch changed: the cue says which way.
    Q_INVOKABLE void toggled(bool checked) { play(checked ? Cue::ToggleOn : Cue::ToggleOff); }

protected:
    // Protected on purpose, as ThemeSource's: a default-constructible singleton would be built by QML
    // directly, and the host's provider would never run.
    explicit Sfx(QObject *parent = nullptr);

    // The sink: the kit's default plays nothing.
    virtual void play(Cue cue);
};
