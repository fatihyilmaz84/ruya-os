#include "WindowGuard.h"

#include <QCoreApplication>
#include <QEvent>
#include <QGuiApplication>
#include <QQmlEngine>
#include <QQuickWindow>
#include <QRegularExpression>
#include <QtTest/QTest>

WindowGuard::WindowGuard(QObject *parent)
    : QObject(parent)
{
    // Name the cause at the moment it happens, so an activeFocus failure that follows is
    // not mistaken for a product bug, and take the activation back right away.
    // A window that is not back within a second and a half fails the test that is running
    // (T-429), in these words, instead of a random activeFocus line later.
    m_lostTimer.setSingleShot(true);
    m_lostTimer.setInterval(1500);
    connect(&m_lostTimer, &QTimer::timeout, this, [this] {
        if (!m_last || !m_last->isVisible())
            return;                 // the window itself went away: not the desktop
        if (!m_simulated && QGuiApplication::focusWindow())
            return;
        QTest::qFail("TEST WINDOW LOST ACTIVATION: the desktop took focus mid-test and the "
                     "window did not get it back (lock screen or another window); this is "
                     "not a product bug, re-run `shots`",
                     __FILE__, __LINE__);
    });
    // Frame watchdog (RUY-474), `shots` only: see requestStalledFrames().
    if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR")) {
        m_pump.setInterval(250);
        connect(&m_pump, &QTimer::timeout, this, &WindowGuard::requestStalledFrames);
        m_pump.start();
    }
    connect(qGuiApp, &QGuiApplication::focusWindowChanged, this, [this](QWindow *now) {
        if (now) {
            m_last = qobject_cast<QQuickWindow *>(now);
            if (!m_simulated)
                m_lostTimer.stop();
            return;
        }
        handleLoss(true);
    });
}

qreal WindowGuard::testMotion() const
{
    if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR"))
        return 1.0;
    bool ok = false;
    const qreal factor = qEnvironmentVariable("RUYA_TEST_MOTION", QStringLiteral("0.1")).toDouble(&ok);
    return (ok && factor > 0) ? factor : 0.1;
}

bool WindowGuard::fixtureEnabled() const
{
    return qEnvironmentVariableIntValue("RUYA_ACTIVATION_FIXTURE") != 0;
}

void WindowGuard::simulateLoss()
{
    if (m_last)
        m_simulated = true;
    handleLoss(false);
}

void WindowGuard::endSimulation()
{
    m_simulated = false;
    m_lostTimer.stop();
}

QString WindowGuard::ensureActive()
{
    applyTestMotion();
    // Counts for the test function that begins with this call (Qt Test forgets it at its end).
    QTest::failOnWarning(QRegularExpression(QStringLiteral("Binding loop detected")));
    QQuickWindow *win = nullptr;
    const auto windows = QGuiApplication::topLevelWindows();
    for (QWindow *w : windows) {
        if (auto *q = qobject_cast<QQuickWindow *>(w); q && q->isVisible()) {
            win = q;
            break;
        }
    }
    if (!win)
        return {};
    if (QGuiApplication::focusWindow() == win)
        return {};
    win->requestActivate();
    if (QTest::qWaitForWindowActive(win, 3000))
        return {};
    return QStringLiteral("test window is not active: the desktop took focus "
                          "(lock screen or another window); re-run `shots`");
}

// A GPU test window can stop turning update requests into frames while expose events still draw
// (RUY-474): QWindow::requestUpdate() delivers nothing, no frame is swapped, no item is polished, a
// ListView makes no delegates and the sg animation driver stands still, so every wait on a layout
// or a fade times out for no code reason. Whenever no window has swapped a frame for a quarter of
// a second, deliver the update request ourselves (an idle scene then draws one frame per 250 ms,
// which costs nothing; a healthy scene that is changing never reaches the quarter second).
void WindowGuard::requestStalledFrames()
{
    const auto windows = QGuiApplication::topLevelWindows();
    for (QWindow *w : windows) {
        auto *q = qobject_cast<QQuickWindow *>(w);
        if (!q || !q->isVisible())
            continue;
        if (!m_watched.contains(q)) {
            m_watched.insert(q);
            connect(q, &QQuickWindow::frameSwapped, this, [this] { ++m_frames; });
            connect(q, &QObject::destroyed, this, [this, q] { m_watched.remove(q); });
        }
    }
    if (m_frames == m_framesSeen) {
        for (QWindow *w : m_watched)
            QCoreApplication::postEvent(w, new QEvent(QEvent::UpdateRequest));
    }
    m_framesSeen = m_frames;
}

// Offscreen tests do not look at the animation, only at its end: they would spend most of their
// time waiting for fades. Every test starts with a short motion scale (Theme.motionFactor 0.1
// instead of 1, so all duration tokens are a tenth): init() calls ensureActive(), so a test
// that changes the factor in its body (or a cleanup() that resets it) is put back for the next.
// A test whose subject is a duration sets Theme.motionFactor = 1.0 itself in init(), after the
// windowGuard line, with a comment saying so (tst_glide, tst_motion, tst_sound_ui, ...).
// `shots` (RUYA_SHOTS_DIR) renders the real thing and keeps motion at 1; RUYA_TEST_MOTION=<factor>
// overrides the scale (1 = as designed).
void WindowGuard::applyTestMotion()
{
    if (!qEnvironmentVariableIsEmpty("RUYA_SHOTS_DIR"))
        return;
    auto *engine = qobject_cast<QQmlEngine *>(parent());
    if (!engine)
        return;
    if (QObject *theme = engine->singletonInstance<QObject *>("RuyaKit", "Theme"))
        theme->setProperty("motionFactor", testMotion());
}

void WindowGuard::handleLoss(bool reactivate)
{
    if (!m_last || !m_last->isVisible())
        return;
    qWarning("RuyaKit test: TEST WINDOW LOST ACTIVATION (the desktop took focus); "
             "a focus failure right after this is not a product bug, re-run `shots`");
    m_lostTimer.start();
    if (!reactivate)
        return;
    QPointer<QQuickWindow> w = m_last;
    QTimer::singleShot(0, this, [w] {
        if (w)
            w->requestActivate();
    });
}
