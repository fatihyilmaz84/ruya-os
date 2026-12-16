#include "PadKeys.h"

#include "KitUiReader.h"
#include "PadDevices.h"
#include "PadMapper.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QJsonObject>
#include <QJsonValue>
#include <QKeyEvent>
#include <QWindow>

#include <utility>

namespace {
void deliver(QWindow *window, QEvent::Type type, int key, bool autoRepeat)
{
    QKeyEvent event(type, key, Qt::NoModifier, QString(), autoRepeat);
    QCoreApplication::sendEvent(window, &event);
}
} // namespace

PadKeys::PadKeys(KitUiReader *reader, PadIo *io, QObject *parent)
    : QObject(parent)
    , m_reader(reader)
    , m_devices(new PadDevices(PadDevices::Mode::App, io, this))
    , m_mapper(std::make_unique<PadMapper>())
{
    m_mapper->setGuide(false);   // Guide in an app is the shell's (KEY_HOMEPAGE from ruya-inputd)
    connect(m_devices, &PadDevices::axisRange, this,
            [this](int, int code, int minimum, int maximum) { m_mapper->setAxisRange(code, minimum, maximum); });
    connect(m_devices, &PadDevices::padEvent, this, &PadKeys::padEvent);
    connect(m_devices, &PadDevices::gone, this, &PadKeys::releaseAll);
    if (reader)
        connect(reader, &KitUiReader::changed, this, &PadKeys::applyConfirm);
    applyConfirm();
    if (qGuiApp)
        connect(qGuiApp, &QGuiApplication::focusWindowChanged, this, &PadKeys::releaseAll);
    connect(&m_timer, &QTimer::timeout, this, &PadKeys::repeat);
}

PadKeys::~PadKeys() = default;

void PadKeys::start()
{
    m_devices->start();
}

// ui.json's pad1Confirm: "east" makes east confirm; anything else (south, none, no file yet) south, the
// virtual pad's position and ruya-inputd's default.
void PadKeys::applyConfirm()
{
    const QJsonObject ui = m_reader ? m_reader->values() : QJsonObject();
    const bool east = ui.value(QLatin1String("pad1Confirm")).toString() == QLatin1String("east");
    m_mapper->setConfirm(east ? PadMapper::Confirm::East : PadMapper::Confirm::South);
}

void PadKeys::padEvent(int, int type, int code, int value)
{
    for (const PadMapper::KeyEvent &key : m_mapper->handle(type, code, value))
        send(key.key, key.pressed);
}

void PadKeys::send(int key, bool pressed)
{
    if (!pressed) {
        if (!m_sent.removeOne(key))
            return;   // its press was dropped (no focus window) or already released
        if (key == m_repeatKey)
            stopRepeat();
        if (m_target)
            deliver(m_target, QEvent::KeyRelease, key, false);
        return;
    }
    QWindow *window = QGuiApplication::focusWindow();
    if (!window)
        return;   // nobody to type into: dropped
    m_target = window;
    m_sent.append(key);
    deliver(window, QEvent::KeyPress, key, false);
    m_repeatKey = key;   // the last key pressed repeats
    m_timer.start(RepeatDelayMs);
}

void PadKeys::repeat()
{
    if (!m_target || !m_sent.contains(m_repeatKey)) {
        stopRepeat();
        return;
    }
    m_timer.setInterval(RepeatIntervalMs);
    // As Qt's Wayland client repeats a key: a release and a press, both auto-repeats.
    deliver(m_target, QEvent::KeyRelease, m_repeatKey, true);
    deliver(m_target, QEvent::KeyPress, m_repeatKey, true);
}

void PadKeys::stopRepeat()
{
    m_timer.stop();
    m_repeatKey = 0;
}

// Every key the window holds goes up there; the pad's buttons that are still down give nothing until they are
// pressed again.
void PadKeys::releaseAll()
{
    m_mapper->releaseEverything();
    stopRepeat();
    const QList<int> held = std::exchange(m_sent, {});
    if (!m_target)
        return;
    for (int key : held)
        deliver(m_target, QEvent::KeyRelease, key, false);
}
