#pragma once

#include "VblankClock.h"

#include <QBasicTimer>
#include <QMutex>
#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QQmlParserStatus>
#include <QQuickWindow>

// Starts a frame as late as it safely can while an app is in front (ADR-075 points 1 and 2, RUY-2559;
// 02-shell.md §1.5): it holds the window's `QEvent::UpdateRequest`, which makes the render loop draw, until
// "next vblank minus budget", so the picture of the app that is drawn is a fresh one. Off by default:
// RUYA_FRAME_PACER=1 switches it on. Off, it has no event filter, no connection and never asks the clock.
//
// The budget starts at min(StartBudgetNs, a third of the refresh). A frame's work (the release of the event to
// `afterRendering`, a late timer included) plus MarginNs raises it at once, and so does a late flip: at
// `frameSwapped` the vblank the frame was for has passed, which is also how a GPU that was late with the
// frame before shows. It falls slowly. Above half a refresh, or without a vblank clock, frames are drawn as
// without the pacer, and it tries again after a pause that grows.
//
// One frame per vblank: a frame is never for a vblank that the picture before it takes, or the queue of
// pictures would fill up again. So after a late flip one refresh is left out.
//
// A held event is never lost (the scene may stay dirty without asking again): it goes on at once when the app
// leaves the front, the pacer is switched off or gets another clock, at its deadline when the clock object is
// destroyed, and after MaxHoldRefreshes in every case.
//
// Threads: the filter, the timer and the clock are on the GUI thread. The window's three signals come from the
// render thread in the threaded render loop, connected directly; m_mutex guards what both use.
class FramePacer : public QObject, public QQmlParserStatus
{
    Q_OBJECT
    Q_INTERFACES(QQmlParserStatus)
    QML_ELEMENT

    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    // A QObject that implements VblankClock.
    Q_PROPERTY(QObject *clock READ clock WRITE setClock NOTIFY clockChanged)
    Q_PROPERTY(bool appInFront READ appInFront WRITE setAppInFront NOTIFY appInFrontChanged)

public:
    static constexpr qint64 StartBudgetNs = 4500 * 1000;
    // On top of the measured work: the vblank interval before the timestamp, the swap and the flip call.
    static constexpr qint64 MarginNs = 1500 * 1000;
    static constexpr int LateStepParts = 16;       // a late flip adds a 16th of a refresh
    static constexpr int FallParts = 40000;        // a frame takes back a 40000th of a refresh: 1 ms in 40 s
    static constexpr int MaxHoldRefreshes = 2;     // one, and the one left out after a late flip
    static constexpr qint64 FirstPauseNs = 1000LL * 1000 * 1000;
    static constexpr qint64 MaxPauseNs = 60 * FirstPauseNs;
    static constexpr qint64 SteadyNs = 10 * FirstPauseNs;   // paced this long, the next pause is a first one again

    explicit FramePacer(QObject *parent = nullptr);
    ~FramePacer() override;

    // RUYA_FRAME_PACER=1 (main.cpp asks too: Qt's own wait before an UpdateRequest has to go with it).
    static bool switchedOn();

    QQuickWindow *window() const { return m_window; }
    void setWindow(QQuickWindow *window);
    QObject *clock() const { return m_clock; }
    void setClock(QObject *clock);
    bool appInFront() const { return m_appInFront; }
    void setAppInFront(bool on);
    bool enabled() const { return m_enabled; }
    void setEnabled(bool on);

    bool holding() const { return m_held; }
    qint64 budgetNs() const;   // 0 before the first paced frame and while it stands back

    void classBegin() override {}
    void componentComplete() override;
    bool eventFilter(QObject *watched, QEvent *event) override;

signals:
    void windowChanged();
    void clockChanged();
    void appInFrontChanged();

protected:
    // The tests' seams: the time (CLOCK_MONOTONIC on Linux, as the kernel's vblanks; also called from the
    // render thread), the screen mode's rate, and the one timer, whose end is deadlineReached().
    virtual qint64 nowNs() const;
    virtual double modeHz() const;
    virtual void arm(int ms);
    void deadlineReached();
    void timerEvent(QTimerEvent *event) override;

private:
    struct Frame
    {
        qint64 vblank = -1;      // the vblank it is for, -1 when it was not paced
        qint64 start = -1;       // when its work began, -1 when its work and its flip say nothing
        qint64 period = 0;
        bool raised = false;     // its work has raised the budget already
    };

    void attach();
    void detach();
    bool hold();
    void release(bool paced);
    void releaseSoon();
    void standBack(const char *why, qint64 now);
    void measurePeriod(const VblankClock::Vblank &vblank);
    // With m_mutex held.
    int aimAt(qint64 vblank, qint64 now);
    qint64 vblankAfter(qint64 ns) const;
    qint64 freeVblank(qint64 from) const;

    // The window's signals.
    void onSynchronizing();
    void onRendered();
    void onSwapped();

    QPointer<QQuickWindow> m_window;
    QPointer<QObject> m_clock;
    bool m_enabled = false;
    bool m_appInFront = false;
    bool m_attached = false;
    QBasicTimer m_timer;

    bool m_held = false;
    bool m_sending = false;        // our own event is on its way to the window
    qint64 m_heldSince = 0;
    qint64 m_target = 0;           // the vblank the held frame is for
    qint64 m_deadline = 0;

    std::optional<VblankClock::Vblank> m_lastVblank;
    qint64 m_period = 0;           // measured; 0 before the first two vblanks
    bool m_clockSaid = false;      // the journal knows whether there is a clock
    bool m_hadClock = false;

    qint64 m_pausedUntil = 0;
    qint64 m_pause = 0;
    qint64 m_pacingSince = -1;     // -1 while it stands back

    mutable QMutex m_mutex;        // guards what follows
    qint64 m_budget = 0;
    qint64 m_grid = 0;             // a vblank, and the refresh from there on
    qint64 m_gridPeriod = 0;
    Frame m_next;                  // released; the next sync takes it
    Frame m_drawing;
    bool m_inFlight = false;       // synced and not swapped yet
    qint64 m_lastSwap = -1;
};
