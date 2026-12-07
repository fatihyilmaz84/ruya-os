#include "KeySender.h"

#include <QCoreApplication>
#include <QKeyEvent>
#include <QQuickWindow>

KeySender::KeySender(QObject *parent)
    : QObject(parent)
{
}

void KeySender::press(QQuickWindow *window, int key, bool autoRepeat)
{
    send(window, QEvent::KeyPress, key, autoRepeat);
}

void KeySender::release(QQuickWindow *window, int key)
{
    send(window, QEvent::KeyRelease, key, false);
}

void KeySender::hold(QQuickWindow *window, int key, int repeats)
{
    press(window, key, false);
    for (int i = 0; i < repeats; ++i)
        press(window, key, true);
    release(window, key);
}

void KeySender::send(QQuickWindow *window, QEvent::Type type, int key, bool autoRepeat)
{
    if (!window)
        return;
    // Return and Enter carry their character, as a keyboard sends them; the other keys none.
    const QString text = key == Qt::Key_Return ? QStringLiteral("\r") : key == Qt::Key_Enter ? QStringLiteral("\n") : QString();
    QKeyEvent event(type, key, Qt::NoModifier, text, autoRepeat);
    QCoreApplication::sendEvent(window, &event);
}
