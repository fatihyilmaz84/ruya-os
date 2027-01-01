#include "FramePacer.h"

#include <QCoreApplication>
#include <QEvent>
#include <QMutexLocker>
#include <QScopedValueRollback>
#include <QScreen>
#include <QTimerEvent>

#include <algorithm>
#include <chrono>

namespace {
constexpr qint64 NsPerSecond = 1000LL * 1000 * 1000;
constexpr qint64 NsPerMs = 1000 * 1000;
} // namespace

FramePacer::FramePacer(QObject *parent)
    : QObject(parent)
    , m_enabled(switchedOn())
{
}

FramePacer::~FramePacer()
{
    detach();
}

bool FramePacer::switchedOn()
{
    return qgetenv("RUYA_FRAME_PACER") == "1";
}

void FramePacer::componentComplete()
{
    qInfo("ruya-shell: frame pacer %s", m_enabled ? "on" : "off");
}

void FramePacer::setWindow(QQuickWindow *window)
{
    if (window == m_window)
        return;
    detach();
    m_window = window;
    attach();
    emit windowChanged();
}

void FramePacer::setClock(QObject *clock)
{
    if (clock == m_clock)
        return;
    releaseSoon();
    m_clock = clock;
    m_lastVblank.reset();
    emit clockChanged();
}

void FramePacer::setEnabled(bool on)
{
    if (on == m_enabled)
        return;
    m_enabled = on;
    if (on)
        attach();
    else
        detach();
}

void FramePacer::setAppInFront(bool on)
{
    if (on == m_appInFront)
        return;
    m_appInFront = on;
    if (on) {
        // Another app, another load: from the start.
        m_pausedUntil = 0;
        m_pause = 0;
        m_pacingSince = -1;
        QMutexLocker lock(&m_mutex);
        m_budget = 0;
    } else {
        releaseSoon();
    }
    emit appInFrontChanged();
}

qint64 FramePacer::budgetNs() const
{
    QMutexLocker lock(&m_mutex);
    return m_budget;
}

void FramePacer::attach()
{
    if (m_attached || !m_enabled || !m_window)
        return;
    m_attached = true;
    m_window->installEventFilter(this);
    connect(m_window, &QQuickWindow::beforeSynchronizing, this, &FramePacer::onSynchronizing, Qt::DirectConnection);
    connect(m_window, &QQuickWindow::afterRendering, this, &FramePacer::onRendered, Qt::DirectConnection);
    connect(m_window, &QQuickWindow::frameSwapped, this, &FramePacer::onSwapped, Qt::DirectConnection);
}

// The held event goes to the window it was taken from, in the event loop's next turn: posted, as this pacer may
// be on its way out. Without a window there is nothing left to draw.
void FramePacer::detach()
{
    m_timer.stop();
    if (m_attached && m_window) {
        m_window->removeEventFilter(this);
        disconnect(m_window, nullptr, this, nullptr);
        if (m_held)
            QCoreApplication::postEvent(m_window, new QEvent(QEvent::UpdateRequest));
    }
    m_attached = false;
    m_held = false;
    QMutexLocker lock(&m_mutex);
    m_next = {};
    m_drawing = {};
    m_inFlight = false;
    m_lastSwap = -1;
    m_budget = 0;
}

bool FramePacer::eventFilter(QObject *watched, QEvent *event)
{
    if (watched != m_window || event->type() != QEvent::UpdateRequest || m_sending)
        return false;
    return m_held || hold();   // one held event draws everything that changed until then
}

// True when the event is held, or sent on here as a paced one; false lets this very event through.
bool FramePacer::hold()
{
    auto *clock = qobject_cast<VblankClock *>(m_clock.data());
    if (!m_appInFront || !clock)
        return false;
    const qint64 now = nowNs();
    if (now < m_pausedUntil)
        return false;

    const std::optional<VblankClock::Vblank> vblank = clock->last();
    const bool usable = vblank && vblank->ns > 0 && vblank->ns < now + NsPerSecond / 10;   // a stamp inside the vblank is a little ahead
    if (!m_clockSaid || usable != m_hadClock) {
        m_clockSaid = true;
        m_hadClock = usable;
        if (usable)
            qInfo("ruya-shell: frame pacer: vblank clock, screen mode %.2f Hz", modeHz());
        else
            qInfo("ruya-shell: frame pacer: no vblank clock, drawing as without it");
    }
    if (!usable) {
        m_lastVblank.reset();
        standBack(nullptr, now);
        return false;
    }
    measurePeriod(*vblank);

    qint64 budget = 0;
    bool over = false;
    int ms = 0;
    {
        QMutexLocker lock(&m_mutex);
        m_grid = vblank->ns;
        m_gridPeriod = m_period;
        if (m_budget == 0)
            m_budget = std::min(StartBudgetNs, m_period / 3);
        budget = m_budget;
        over = budget > m_period / 2;
        if (!over) {
            if (m_pacingSince < 0)
                m_pacingSince = now;
            m_heldSince = now;
            ms = aimAt(freeVblank(now + budget), now);
        }
    }
    if (over) {
        standBack(qPrintable(QStringLiteral("a frame needs %1 ms of %2").arg(budget / 1e6, 0, 'f', 1).arg(m_period / 1e6, 0, 'f', 1)), now);
        return false;
    }
    m_held = true;
    if (ms > 0)
        arm(ms);
    else
        release(true);
    return true;
}

void FramePacer::deadlineReached()
{
    if (!m_held)
        return;
    if (!m_appInFront || !m_clock) {
        release(false);
        return;
    }
    const qint64 now = nowNs();
    int ms = 0;
    {
        QMutexLocker lock(&m_mutex);
        // The picture before was late and takes this vblank. One that is still in flight is not waited for: the
        // render loop does that, and the frame after this one leaves the refresh out.
        if (const qint64 free = freeVblank(m_target - m_gridPeriod / 2); free > m_target)
            ms = aimAt(free, now);
    }
    if (ms > 0)
        arm(ms);
    else
        release(true);
}

// A new event past the filter: the one that was held lived on its sender's stack.
void FramePacer::release(bool paced)
{
    m_timer.stop();
    m_held = false;
    if (!m_window)
        return;
    if (paced) {
        const qint64 now = nowNs();
        QMutexLocker lock(&m_mutex);
        // With a picture in flight the sync waits for the screen: that is no work of this frame.
        m_next = Frame{m_target, m_inFlight ? -1 : std::min(m_deadline, now), m_gridPeriod, false};
    }
    {
        const QScopedValueRollback sending(m_sending, true);
        QEvent request(QEvent::UpdateRequest);
        QCoreApplication::sendEvent(m_window, &request);
    }
    QMutexLocker lock(&m_mutex);
    m_next = {};   // the sync has taken it, or the window did not draw
}

// In the event loop's next turn: the caller may be a binding, and a release draws.
void FramePacer::releaseSoon()
{
    if (m_held)
        arm(0);
}

void FramePacer::standBack(const char *why, qint64 now)
{
    const bool steady = m_pacingSince >= 0 && now - m_pacingSince >= SteadyNs;
    m_pause = m_pause == 0 || steady ? FirstPauseNs : std::min(2 * m_pause, MaxPauseNs);
    m_pausedUntil = now + m_pause;
    m_pacingSince = -1;
    if (why)
        qInfo("ruya-shell: frame pacer: %s, drawing as without it for %d s", why, int(m_pause / NsPerSecond));
    QMutexLocker lock(&m_mutex);
    m_budget = 0;
}

// The refresh from two vblanks: the mode's rate is a whole number in Qt (59.94 reads as 60), so it is only the
// first guess, and the check on a pair that spans a change of mode or of the counter.
void FramePacer::measurePeriod(const VblankClock::Vblank &vblank)
{
    const double hz = modeHz();
    const qint64 guess = qint64(NsPerSecond / (hz >= 10 && hz <= 1000 ? hz : 60.0));
    if (m_lastVblank && vblank.sequence == m_lastVblank->sequence && m_period > 0)
        return;
    qint64 measured = 0;
    if (m_lastVblank && vblank.sequence > m_lastVblank->sequence)
        measured = (vblank.ns - m_lastVblank->ns) / qint64(vblank.sequence - m_lastVblank->sequence);
    m_period = measured > guess / 2 && measured < guess * 2 ? measured : guess;
    m_lastVblank = vblank;
}

// The held frame is for `vblank`: the whole milliseconds to its deadline.
int FramePacer::aimAt(qint64 vblank, qint64 now)
{
    m_target = vblank;
    m_deadline = std::min(vblank - m_budget, m_heldSince + MaxHoldRefreshes * m_gridPeriod);
    return int((m_deadline - now) / NsPerMs);
}

// The first vblank after `ns`, and after the last one the kernel counted.
qint64 FramePacer::vblankAfter(qint64 ns) const
{
    return m_grid + std::max<qint64>(1, (ns - m_grid) / m_gridPeriod + 1) * m_gridPeriod;
}

// The first vblank from `from` on that no picture takes. The last one swapped takes the vblank after its swap.
qint64 FramePacer::freeVblank(qint64 from) const
{
    qint64 vblank = vblankAfter(from - 1);
    qint64 taken = m_drawing.vblank;
    if (m_lastSwap >= 0)
        taken = std::max(taken, m_grid + ((m_lastSwap - m_grid) >= 0 ? (m_lastSwap - m_grid) / m_gridPeriod + 1 : 0) * m_gridPeriod);
    while (taken >= 0 && vblank < taken + m_gridPeriod / 2)
        vblank += m_gridPeriod;
    return vblank;
}

// The render loop takes the released frame (the GUI thread waits in the sync). A frame nobody released (an
// expose, a grab, no app in front) is an unpaced one.
void FramePacer::onSynchronizing()
{
    QMutexLocker lock(&m_mutex);
    m_drawing = m_next;
    m_next = {};
    m_inFlight = true;
}

void FramePacer::onRendered()
{
    const qint64 now = nowNs();
    QMutexLocker lock(&m_mutex);
    if (m_drawing.start < 0 || m_budget == 0)
        return;
    const qint64 needed = now - m_drawing.start + MarginNs;
    m_drawing.raised = needed > m_budget;
    m_budget = std::max(needed, m_budget - m_drawing.period / FallParts);
}

void FramePacer::onSwapped()
{
    const qint64 now = nowNs();
    QMutexLocker lock(&m_mutex);
    // A frame that was released with a picture in flight is late because of that one, which has been counted.
    const bool late = m_drawing.start >= 0 && now >= m_drawing.vblank;
    if (late && !m_drawing.raised && m_budget > 0)
        m_budget += m_drawing.period / LateStepParts;
    m_lastSwap = now;
    m_inFlight = false;
    m_drawing = {};
}

qint64 FramePacer::nowNs() const
{
    return std::chrono::duration_cast<std::chrono::nanoseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

double FramePacer::modeHz() const
{
    const QScreen *screen = m_window ? m_window->screen() : nullptr;
    return screen ? screen->refreshRate() : 0;
}

void FramePacer::arm(int ms)
{
    m_timer.start(ms, Qt::PreciseTimer, this);
}

void FramePacer::timerEvent(QTimerEvent *event)
{
    if (event->timerId() != m_timer.timerId())
        return QObject::timerEvent(event);
    m_timer.stop();
    deadlineReached();
}
