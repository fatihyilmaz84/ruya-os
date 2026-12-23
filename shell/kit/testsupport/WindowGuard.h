#pragma once

#include <QObject>
#include <QPointer>
#include <QSet>
#include <QTimer>

class QQuickWindow;
class QWindow;

// RuyaKit's test support (RUY-1568, target RuyaKitTestSupport): what a Qt Quick test runner of the shell or
// of an app installs as the context property `windowGuard`, parented to the test's engine, so every test's
// init() can start with `verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())` (T-127).
// Not part of the runtime kit: only test executables link it.
//
// `shots` runs on real windows, and when the desktop takes activation away, activeFocus goes false and every
// later focus assertion fails for a reason that has nothing to do with the product. Re-activate, or say
// plainly that it did not work. It also makes a QML binding loop warning fail the test that is running (RUY-2070),
// sets the test motion scale (T-463) and, under `shots`, keeps a
// stalled GPU window drawing (RUY-474).
class WindowGuard : public QObject
{
    Q_OBJECT
    // The red-by-design fixtures of what this guard checks run (RUYA_ACTIVATION_FIXTURE=1): tst_window_lost_fixture.qml,
    // tst_binding_loop_fixture.qml.
    Q_PROPERTY(bool fixtureEnabled READ fixtureEnabled CONSTANT)
    // The motion factor each test starts with (T-463): 0.1, RUYA_TEST_MOTION when it is a number above 0,
    // 1 under `shots`. tst_test_motion.qml asserts that Theme.motionFactor is this at the start of a test.
    Q_PROPERTY(qreal testMotion READ testMotion CONSTANT)

public:
    // `parent` is the test's QQmlEngine: applyTestMotion() reads its Theme.
    explicit WindowGuard(QObject *parent = nullptr);

    qreal testMotion() const;
    bool fixtureEnabled() const;

    // For tst_window_lost_fixture.qml: behave as if the desktop took the focus and
    // never gave it back, without needing a real desktop.
    Q_INVOKABLE void simulateLoss();
    Q_INVOKABLE void endSimulation();

    // Returns "" when the test window is active, else the failure message.
    // Every call also sets the test motion scale (T-463, see applyTestMotion()) and, for the running test function,
    // turns a "Binding loop detected" warning into a failure (RUY-2070).
    Q_INVOKABLE QString ensureActive();

private:
    void requestStalledFrames();
    void applyTestMotion();
    void handleLoss(bool reactivate);

    QTimer m_pump;
    QSet<QWindow *> m_watched;
    quint64 m_frames = 0;
    quint64 m_framesSeen = 0;

    QPointer<QQuickWindow> m_last;
    QTimer m_lostTimer;
    bool m_simulated = false;
};
