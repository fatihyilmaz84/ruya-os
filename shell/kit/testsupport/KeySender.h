#pragma once

#include <QEvent>
#include <QObject>

class QQuickWindow;

// RuyaKitTestSupport's key sender (RUY-1592): what a Qt Quick test runner of the shell or of an app installs as the
// context property `keySender` (`new KeySender(engine)`), so a test can send what a held key sends: QtTest's
// `keyClick` and `keyPress` cannot set `QKeyEvent::isAutoRepeat`. A real key held down is one press, then
// auto-repeat presses, then one release; a control that acts on a press must act on the first only (04 §5,
// ControlState.once). Every call goes to the window, as the platform delivers a key: the item with the active
// focus gets it. Not part of the runtime kit: only test executables link it.
class KeySender : public QObject
{
    Q_OBJECT

public:
    explicit KeySender(QObject *parent = nullptr);

    // One press of `key` (Qt.Key_Return, ...): the first of a hold, or with `autoRepeat` one of its repeats.
    Q_INVOKABLE void press(QQuickWindow *window, int key, bool autoRepeat = false);
    // The release of `key` (the last of a hold; a repeat of the release is never sent).
    Q_INVOKABLE void release(QQuickWindow *window, int key);
    // A key held down: the press, `repeats` auto-repeat presses, the release.
    Q_INVOKABLE void hold(QQuickWindow *window, int key, int repeats);

private:
    static void send(QQuickWindow *window, QEvent::Type type, int key, bool autoRepeat);
};
