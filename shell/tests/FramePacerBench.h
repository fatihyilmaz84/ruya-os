#pragma once

#include "FramePacer.h"

#include <QCoreApplication>
#include <QEvent>
#include <QObject>
#include <QQuickWindow>
#include <QString>
#include <QVector>

#include <algorithm>
#include <cmath>
#include <functional>
#include <limits>
#include <memory>

class FakeVblankClock : public QObject, public VblankClock
{
    Q_OBJECT
    Q_INTERFACES(VblankClock)
public:
    std::optional<Vblank> last() override
    {
        ++asked;
        if (broken)
            return std::nullopt;
        Vblank vblank = source();
        vblank.ns += ahead;
        return vblank;
    }
    std::function<Vblank()> source;
    int asked = 0;
    bool broken = false;
    qint64 ahead = 0;
};

// A screen, a render loop and an app on a fake clock around the real FramePacer (RUY-2559, tst_frame_pacer.qml):
// nothing waits and nothing is drawn. The screen flips at its vblanks; the render loop is Qt's threaded one as
// ADR-075 describes it: the sync waits for the render thread, whose swap waits for the flip before. Every check
// returns "" or what is wrong.
class FramePacerBench : public QObject
{
    Q_OBJECT
public:
    using QObject::QObject;

    // At full rate every vblank gets one picture, and it is a fresh one.
    Q_INVOKABLE QString rate(double hz, double startBudgetMs)
    {
        Rig rig(hz);
        rig.pacer->setAppInFront(true);
        rig.request();
        if (!near(rig.pacer->budgetNs(), ns(startBudgetMs), 20000))
            return say("the start budget is %1 ms", rig.pacer->budgetNs());
        rig.fullRate = true;
        rig.run(2000);
        const int from = 5;   // the period is measured from the second frame on
        if (const QString wrong = rig.steady(from); !wrong.isEmpty())
            return wrong;
        // At 120 Hz the start is less than the work and its margin, and the budget follows the work.
        const qint64 most = std::max(ns(startBudgetMs), rig.work + FramePacer::MarginNs) + 20000;
        const qint64 oldest = rig.oldest(from);
        if (oldest > most + ns(1))   // whole milliseconds, rounded down
            return say("a picture was %1 ms old", oldest);
        if (rig.pacer->budgetNs() > most)
            return say("the budget rose to %1 ms", rig.pacer->budgetNs());
        return {};
    }

    // The mode's rate is only the first guess: the refresh is measured.
    Q_INVOKABLE QString wrongModeRate()
    {
        Rig rig(60);
        rig.pacer->hz = 50;
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(1000);
        if (const QString wrong = rig.steady(5); !wrong.isEmpty())
            return wrong;
        return rig.oldest(5) <= ns(5.52) ? QString() : say("a picture was %1 ms old", rig.oldest(5));
    }

    // The same load without the pacer: every event passes as it comes, and a picture waits two refreshes.
    Q_INVOKABLE QString off()
    {
        Rig rig(60, false);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(1000);
        if (rig.clock.asked != 0 || rig.pacer->armed != 0)
            return QStringLiteral("the clock was asked or a timer started");
        if (rig.window->ownEvents != 0)
            return QStringLiteral("an event was not the sender's own");
        if (rig.oldest(5) < ns(25))
            return say("the bench's own queue is only %1 ms", rig.oldest(5));
        return rig.steady(5);
    }

    Q_INVOKABLE QString switchValue()
    {
        const QByteArray before = qgetenv("RUYA_FRAME_PACER");
        QString wrong;
        const auto want = [&wrong](bool on, const char *what) {
            if (FramePacer::switchedOn() != on || FramePacer().enabled() != on)
                wrong += QLatin1String(what);
        };
        qunsetenv("RUYA_FRAME_PACER");
        want(false, "unset ");
        qputenv("RUYA_FRAME_PACER", "0");
        want(false, "0 ");
        qputenv("RUYA_FRAME_PACER", "1");
        want(true, "1 ");
        if (before.isEmpty())
            qunsetenv("RUYA_FRAME_PACER");
        else
            qputenv("RUYA_FRAME_PACER", before);
        return wrong;
    }

    // Home: no app in front, nothing is held and the clock is not asked.
    Q_INVOKABLE QString noApp()
    {
        Rig rig(60);
        rig.request();
        return rig.draws() == 1 && rig.clock.asked == 0 ? QString() : QStringLiteral("a frame without an app was paced");
    }

    Q_INVOKABLE QString noClock()
    {
        Rig rig(60);
        rig.clock.broken = true;
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(900);
        if (rig.pacer->armed != 0 || rig.window->ownEvents != 0)
            return QStringLiteral("a frame was held without a clock");
        if (rig.clock.asked != 1)
            return QStringLiteral("the clock was asked %1 times in the first pause").arg(rig.clock.asked);
        rig.clock.broken = false;
        rig.run(1000);
        if (rig.pacer->armed == 0)
            return QStringLiteral("the clock came back and nothing is paced");
        // And it goes again, under way.
        rig.clock.broken = true;
        rig.run(100);
        const int armed = rig.pacer->armed;
        const int draws = rig.draws();
        rig.run(500);
        if (rig.pacer->armed != armed || rig.draws() < draws + 25)
            return QStringLiteral("frames were held or lost after the clock had gone");
        return {};
    }

    // A vblank stamp from another clock is no clock.
    Q_INVOKABLE QString clockFromElsewhere()
    {
        Rig rig(60);
        rig.clock.ahead = ns(5000);
        rig.pacer->setAppInFront(true);
        rig.request();
        return rig.draws() == 1 && rig.pacer->armed == 0 ? QString() : QStringLiteral("a frame was held for a vblank far ahead");
    }

    Q_INVOKABLE QString oneHeld()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) + ns(1);
        for (int i = 0; i < 4; ++i)
            rig.request();
        if (!rig.pacer->holding() || rig.draws() != 0 || rig.clock.asked != 1)
            return QStringLiteral("the requests were not held as one");
        rig.run(40);
        return rig.draws() == 1 ? QString() : QStringLiteral("%1 frames for one held event").arg(rig.draws());
    }

    Q_INVOKABLE QString onePerVblank()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) - ns(4.9);   // less than a millisecond to the deadline: on at once
        rig.request();
        if (rig.draws() != 1)
            return QStringLiteral("a frame at its deadline was held");
        rig.now += ns(0.1);
        rig.request();                       // the same vblank could still be reached, but it has its picture
        rig.run(40);
        if (rig.flips != QVector<int>({10, 11}))
            return QStringLiteral("the pictures did not go to two vblanks: ") + rig.flipText();
        return {};
    }

    Q_INVOKABLE QString lateRequest()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) - ns(3);
        rig.request();
        if (rig.draws() != 0)
            return QStringLiteral("a request after the deadline was drawn at once");
        rig.run(40);
        return rig.flips == QVector<int>({11}) ? QString() : QStringLiteral("not the next vblank: ") + rig.flipText();
    }

    // One slow frame: the budget follows at once and falls slowly, one vblank keeps the old picture, and the
    // pictures after it are fresh again (the queue did not stay filled).
    Q_INVOKABLE QString slowFrame()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(500);
        rig.nextWork = ns(6.5);
        const int from = rig.flips.size();
        rig.run(200);
        const qint64 raised = rig.pacer->budgetNs();
        if (raised < ns(7.9) || raised > ns(8.1))   // 6.5 and the margin
            return say("the budget went to %1 ms", raised);
        if (rig.missed(from) != 1)
            return QStringLiteral("%1 vblanks without a new picture: ").arg(rig.missed(from)) + rig.flipText();
        if (rig.oldest(from + 4) > raised + ns(1.1))
            return say("pictures stayed %1 ms old", rig.oldest(from + 4));
        rig.run(10000);
        const qint64 fell = raised - rig.pacer->budgetNs();
        return fell > ns(0.15) && fell < ns(0.35) ? QString() : say("the budget fell %1 ms in 10 s", fell);
    }

    // A missed vblank that the work does not explain (the GPU was late with the flip): a step up, and the
    // queue is empty again.
    Q_INVOKABLE QString missedVblank()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(500);
        const qint64 before = rig.pacer->budgetNs();
        rig.nextGpu = ns(6);
        const int from = rig.flips.size();
        rig.run(200);
        const qint64 step = rig.pacer->budgetNs() - before;
        if (!near(step, ns(1000.0 / 60 / 16), ns(0.02)))
            return say("the budget moved %1 ms", step);
        if (rig.missed(from) > 2)
            return QStringLiteral("%1 vblanks without a new picture: ").arg(rig.missed(from)) + rig.flipText();
        return rig.oldest(from + 5) <= rig.pacer->budgetNs() + ns(1.1) ? QString() : say("pictures stayed %1 ms old", rig.oldest(from + 5));
    }

    // A flip so late that the next picture still waits for it at the deadline after: one cause is one step, and
    // the queue is empty again afterwards.
    Q_INVOKABLE QString pictureInFlight()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.request();
        rig.run(500);
        const qint64 before = rig.pacer->budgetNs();
        rig.nextGpu = ns(20);
        const int from = rig.flips.size();
        rig.run(300);
        const qint64 steps = rig.pacer->budgetNs() - before;
        if (!near(steps, ns(1000.0 / 60 / 16), ns(0.02)))
            return say("the budget moved %1 ms", steps);
        return rig.oldest(from + 6) <= rig.pacer->budgetNs() + ns(1.1) ? QString() : say("pictures stayed %1 ms old", rig.oldest(from + 6));
    }

    // More than half a refresh of work: drawn as without the pacer, tried again after 1, 2, 4 ... s, and paced
    // once the load is gone.
    Q_INVOKABLE QString overHalf()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.work = ns(9);
        rig.request();
        rig.run(900);
        if (rig.window->ownEvents > 3)
            return QStringLiteral("%1 frames were paced over the limit").arg(rig.window->ownEvents);
        rig.run(14000);              // tries after 1, 2, 4 and 8 s
        const int own = rig.window->ownEvents;
        if (own < 4 || own > 15)
            return QStringLiteral("%1 paced frames in 15 s").arg(own);
        if (rig.missed(5) > 15)
            return QStringLiteral("the tries cost %1 vblanks").arg(rig.missed(5));
        rig.work = ns(2);
        rig.run(17000);
        const int from = rig.flips.size();
        rig.run(500);
        return rig.pacer->budgetNs() > 0 && rig.oldest(from) < ns(6) ? QString() : say("not paced again, %1 ms old", rig.oldest(from));
    }

    // The pause is the last app's: another one is paced from its first frame.
    Q_INVOKABLE QString anotherApp()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.work = ns(9);
        rig.request();
        rig.run(500);
        if (rig.pacer->budgetNs() != 0)
            return QStringLiteral("it does not stand back");
        rig.pacer->setAppInFront(false);
        rig.pacer->setAppInFront(true);
        rig.work = ns(2);
        rig.run(50);
        return rig.pacer->budgetNs() > 0 ? QString() : QStringLiteral("the other app waits for the pause");
    }

    // The app leaves the front: the held event goes on in the next turn of the event loop.
    Q_INVOKABLE QString leavesFront()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) + ns(1);
        rig.request();
        rig.pacer->setAppInFront(false);
        if (rig.draws() != 0 || rig.pacer->due != rig.now)
            return QStringLiteral("drawn inside the caller, or not at once");
        rig.run(0);
        if (rig.draws() != 1 || rig.pacer->holding())
            return QStringLiteral("the held event is lost");
        rig.request();
        return rig.draws() == 2 ? QString() : QStringLiteral("still paced");
    }

    Q_INVOKABLE QString switchedOffUnderWay()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) + ns(1);
        rig.request();
        rig.pacer->setEnabled(false);
        QCoreApplication::sendPostedEvents(rig.window.get(), QEvent::UpdateRequest);
        return rig.draws() == 1 && !rig.pacer->holding() ? QString() : QStringLiteral("the held event is lost");
    }

    Q_INVOKABLE QString windowGone()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.now = rig.vblank(10) + ns(1);
        rig.request();
        rig.window.reset();
        rig.now = rig.pacer->due;
        rig.pacer->fire();
        return rig.pacer->holding() ? QStringLiteral("still holding for a window that is gone") : QString();
    }

    // Back from drawing without the pacer the queue is full, so the first frame would wait for two pictures. None is
    // held past two refreshes.
    Q_INVOKABLE QString safetyLimit()
    {
        Rig rig(60);
        rig.pacer->setAppInFront(true);
        rig.fullRate = true;
        rig.work = ns(9);
        rig.request();
        rig.run(900);
        rig.work = ns(2);
        rig.longestHold = 0;
        rig.run(1000);
        return rig.longestHold > rig.period && rig.longestHold <= 2 * rig.period ? QString() : say("held for %1 ms", rig.longestHold);
    }

private:
    static constexpr qint64 Never = std::numeric_limits<qint64>::max();

    static qint64 ns(double ms) { return qint64(std::llround(ms * 1e6)); }
    static bool near(qint64 a, qint64 b, qint64 by) { return std::abs(a - b) <= by; }
    static QString say(const char *what, qint64 value) { return QString::fromLatin1(what).arg(double(value) / 1e6, 0, 'f', 3); }

    class Pacer : public FramePacer
    {
    public:
        explicit Pacer(const qint64 *clock) : m_now(clock) {}
        void fire()
        {
            due = Never;
            deadlineReached();
        }
        qint64 due = Never;
        int armed = 0;
        double hz = 60;

    protected:
        qint64 nowNs() const override { return *m_now; }
        double modeHz() const override { return hz; }
        void arm(int ms) override
        {
            ++armed;
            due = *m_now + qint64(ms) * 1000 * 1000;
        }

    private:
        const qint64 *m_now;
    };

    // Counts the UpdateRequests that reach the window and draws nothing.
    class Window : public QQuickWindow
    {
    public:
        std::function<void()> draw;
        const QEvent *senders = nullptr;   // the event the bench is sending
        int drawn = 0;
        int ownEvents = 0;                 // of them, sent by the pacer

    protected:
        bool event(QEvent *e) override
        {
            if (e->type() != QEvent::UpdateRequest)
                return QQuickWindow::event(e);
            ++drawn;
            ownEvents += e != senders ? 1 : 0;
            draw();
            return true;
        }
    };

    struct Rig
    {
        explicit Rig(double hz, bool on = true)
            : pacer(std::make_unique<Pacer>(&now))
            , window(std::make_unique<Window>())
        {
            setRate(hz);
            now = vblank(3) + ns(2);
            clock.source = [this] {
                const qint64 n = (now - Origin) / period;
                return VblankClock::Vblank{quint64(n), vblank(int(n))};
            };
            window->draw = [this] { draw(); };
            pacer->setEnabled(on);
            pacer->setClock(&clock);
            pacer->setWindow(window.get());
        }
        ~Rig() { pacer.reset(); }

        void setRate(double hz)
        {
            period = qint64(1e9 / hz);
            pacer->hz = std::round(hz);   // as Qt's refreshRate()
        }
        qint64 vblank(int n) const { return Origin + n * period; }
        int vblankFrom(qint64 t) const { return int((t - Origin + period - 1) / period); }
        int draws() const { return window->drawn; }

        void request()
        {
            QEvent e(QEvent::UpdateRequest);
            window->senders = &e;
            QCoreApplication::sendEvent(window.get(), &e);
            window->senders = nullptr;
            if (pacer->holding() && heldAt == Never)
                heldAt = now;
        }

        // The sync, on the GUI thread; the render thread's part follows in step().
        void draw()
        {
            if (heldAt != Never)
                longestHold = std::max(longestHold, now - heldAt);
            heldAt = Never;
            while (renderedAt != Never || swapAt != Never)
                renderStep();
            emit window->beforeSynchronizing();
            latched = now;
            renderedAt = now + (nextWork > 0 ? nextWork : work);
            nextWork = 0;
            if (fullRate)
                requestAt = now + ns(0.3);
        }
        void renderStep()
        {
            if (renderedAt != Never) {
                now = std::max(now, renderedAt);
                renderedAt = Never;
                emit window->afterRendering();
                swapAt = flips.isEmpty() ? now : std::max(now, vblank(flips.last()));   // one flip at a time
                return;
            }
            now = std::max(now, swapAt);
            swapAt = Never;
            const int next = flips.isEmpty() ? 0 : flips.last() + 1;
            flips.append(std::max(next, vblankFrom(now + 1 + (nextGpu > 0 ? nextGpu : ns(0.5)))));
            nextGpu = 0;
            ages.append(vblank(flips.last()) - latched);
            emit window->frameSwapped();
        }
        void run(double ms)
        {
            const qint64 end = now + ns(ms);
            for (;;) {
                const qint64 render = std::min(renderedAt, swapAt);
                const qint64 next = std::min({render, requestAt, pacer->due});
                if (next > end)
                    break;
                now = std::max(now, next);
                if (next == render) {
                    renderStep();
                } else if (next == pacer->due) {
                    pacer->fire();
                } else {
                    requestAt = Never;
                    request();
                }
            }
            now = std::max(now, end);
        }

        int missed(int from) const
        {
            int count = 0;
            for (int i = std::max(1, from); i < flips.size(); ++i)
                count += flips[i] - flips[i - 1] - 1;
            return count;
        }
        QString steady(int from) const
        {
            if (flips.size() < from + 20)
                return QStringLiteral("only %1 pictures").arg(flips.size());
            return missed(from) == 0 ? QString() : QStringLiteral("%1 vblanks without a new picture").arg(missed(from));
        }
        qint64 oldest(int from) const { return from < ages.size() ? *std::max_element(ages.begin() + from, ages.end()) : Never; }
        QString flipText() const
        {
            QStringList list;
            for (int i = std::max(0, int(flips.size()) - 20); i < flips.size(); ++i)
                list.append(QString::number(flips[i]));
            return list.join(QLatin1Char(' '));
        }

        static constexpr qint64 Origin = 1000LL * 1000 * 1000;
        qint64 now = 0;
        qint64 period = 0;
        qint64 work = ns(2);
        qint64 nextWork = 0;       // the next frame's, once
        qint64 nextGpu = 0;        // how long its flip waits for the GPU, once
        bool fullRate = false;     // the app asks for a frame right after every sync
        qint64 requestAt = Never;
        qint64 renderedAt = Never;
        qint64 swapAt = Never;
        qint64 latched = 0;
        qint64 heldAt = Never;
        qint64 longestHold = 0;
        QVector<int> flips;        // the vblank of each picture
        QVector<qint64> ages;      // how old it is there
        FakeVblankClock clock;
        std::unique_ptr<Pacer> pacer;
        std::unique_ptr<Window> window;
    };
};
