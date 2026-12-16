#pragma once

#include "RuyaAppHostGlobal.h"

#include <QList>
#include <QObject>
#include <QPointer>
#include <QTimer>

#include <memory>

class KitUiReader;
class PadDevices;
class PadIo;
class PadMapper;
class QWindow;

// A first-party app's pad (ADR-015 A3.3, A4; RUY-1788): seat 1's virtual pad, read by the kit's PadDevices in
// its app mode (exactly `ruya-input/pad1`, read-only, never a grab, no fallback to another pad) and turned into
// the console's navigation keys by PadMapper, the same table as ruya-inputd's and the shell's emergency reader.
// Two things differ from the shell: south or east confirms as ui.json's `pad1Confirm` says (the other goes
// back; "south" until the file says "east"), and BTN_MODE gives nothing (Guide in an app is the shell's:
// ruya-inputd sends it to the compositor as KEY_HOMEPAGE). Pad input carries the signed-in profile's authority,
// never more (A3.3 amendment): nothing here checks where a node or an event came from.
//
// The keys go to QGuiApplication::focusWindow() as QKeyEvents, as the shell's KeyRouter sends its own; with no
// focus window a key is dropped. A held key repeats as a Wayland keyboard's does under the console's compositor
// (QWaylandKeyboard's repeat info, which Qt's Wayland client applies): after RepeatDelayMs, every
// RepeatIntervalMs, a release and a press with `autoRepeat` set (ControlState.once ignores them on Accept and
// Back), for the last key pressed only (a press of another key moves the repeat to it; that key's release stops
// it, and the release of an older key does not). When the focus
// window changes (the app is deactivated, the shell takes the keyboard), every held key is released to the
// window that got its press and the repeat stops; a button still down gives nothing until pressed again. A pad
// that goes (ENODEV, two pad1 nodes, the pads made again) releases its keys the same way.
//
// Started by RuyaAppHost::install() with the app, not per engine, and before the first window: keys are dropped
// until there is one. Experimental (ADR-022): internal to the app host.
class RUYAAPPHOST_EXPORT PadKeys : public QObject
{
    Q_OBJECT

public:
    // Qt Wayland's defaults under the console's compositor (QWaylandKeyboard: repeatDelay 400 ms, repeatRate
    // 40 per second; the shell sets neither).
    static constexpr int RepeatDelayMs = 400;
    static constexpr int RepeatIntervalMs = 1000 / 40;

    // `reader`: ui.json, for pad1Confirm. `io`: the system calls the pad source makes (a test's, which must
    // outlive this), or null for the platform's.
    PadKeys(KitUiReader *reader, PadIo *io, QObject *parent = nullptr);
    ~PadKeys() override;

    // Starts reading pad1.
    void start();
    // The key that repeats now (Qt::Key), 0 for none.
    int repeatingKey() const { return m_timer.isActive() ? m_repeatKey : 0; }

private:
    void applyConfirm();
    void padEvent(int pad, int type, int code, int value);
    void send(int key, bool pressed);
    void repeat();
    void stopRepeat();
    void releaseAll();

    QPointer<KitUiReader> m_reader;
    PadDevices *m_devices = nullptr;
    std::unique_ptr<PadMapper> m_mapper;
    // The keys pressed into a window and not yet released there, and that window: their releases go there.
    QList<int> m_sent;
    QPointer<QWindow> m_target;
    QTimer m_timer;
    int m_repeatKey = 0;
};
