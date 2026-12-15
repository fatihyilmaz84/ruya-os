// RuyaKitPads (ADR-015 A3.3, RUY-1784): the kit's private pad library, tested without QML. PadMapper turns
// one pad's evdev events into the navigation keys of ruya-inputd's Phase 0 table (06 section 8); PadDevices
// is the device source (Linux; here its mock pads only). Moved from the shell's tst_input_emergency.qml
// assertion for assertion when the classes left the shell; the emergency reader's 3 s rule, its pads and the
// Shell stay there. The shoulder buttons joined the table here (RUY-1784): spec 06 section 8.
#include "PadDevices.h"
#include "PadMapper.h"

#include <QPointer>
#include <QSignalSpy>
#include <QStringList>
#include <QTest>

#include <algorithm>

namespace {
constexpr int EvKey = PadMapper::EvKey;
constexpr int EvAbs = PadMapper::EvAbs;
constexpr int AbsX = PadMapper::AbsX;
constexpr int AbsY = PadMapper::AbsY;
constexpr int HatX = PadMapper::AbsHat0X;
constexpr int HatY = PadMapper::AbsHat0Y;
constexpr int BtnSouth = 0x130;
constexpr int BtnEast = 0x131;
constexpr int BtnNorth = 0x133;
constexpr int BtnTl = 0x136;
constexpr int BtnTr = 0x137;
constexpr int BtnTl2 = 0x138;
constexpr int BtnStart = 0x13b;
constexpr int BtnMode = 0x13c;
constexpr int DpadUp = 0x220;
constexpr int DpadRight = 0x223;

// "<Qt key>+" for a press, "<Qt key>-" for a release, in order.
QStringList pressed(const std::vector<PadMapper::KeyEvent> &events)
{
    QStringList out;
    for (const auto &e : events)
        out.append(QString::number(e.key) + (e.pressed ? u'+' : u'-'));
    return out;
}

QString down(int key) { return QString::number(key) + u'+'; }
QString up(int key) { return QString::number(key) + u'-'; }

QList<int> sorted(QList<int> keys)
{
    std::sort(keys.begin(), keys.end());
    return keys;
}

QStringList sorted(QStringList list)
{
    list.sort();
    return list;
}
} // namespace

class TestKitPads : public QObject
{
    Q_OBJECT

private slots:
    // ---- PadMapper ----------------------------------------------------------------------------

    void buttons_map_to_the_navigation_keys_and_release()
    {
        PadMapper m;
        // The shoulders are Phase 0's PrevTab / NextTab (mapping.rs), in the shell and in an app alike.
        const QList<QPair<int, int>> table = { { BtnSouth, Qt::Key_Return }, { BtnEast, Qt::Key_Escape },
                                               { BtnStart, Qt::Key_Menu },   { BtnMode, Qt::Key_HomePage },
                                               { BtnTl, Qt::Key_PageUp },    { BtnTr, Qt::Key_PageDown },
                                               { DpadUp, Qt::Key_Up },       { DpadRight, Qt::Key_Right } };
        for (const auto &row : table) {
            const QByteArray which = "button " + QByteArray::number(row.first, 16);
            QVERIFY2(pressed(m.handle(EvKey, row.first, 1)) == QStringList{ down(row.second) }, which + " presses");
            QCOMPARE(m.heldKeys(), QList<int>{ row.second });
            QVERIFY2(pressed(m.handle(EvKey, row.first, 0)) == QStringList{ up(row.second) }, which + " releases");
            QCOMPARE(m.heldKeys(), QList<int>{});
        }
    }

    void what_is_not_in_the_table_gives_nothing()
    {
        PadMapper m;
        QVERIFY2(m.handle(EvKey, BtnNorth, 1).empty(), "a face button outside the table");
        QVERIFY2(m.handle(EvKey, BtnTl2, 1).empty(), "a trigger's button is not in the table");
        QVERIFY2(m.handle(EvAbs, 0x02, 32767).empty(), "ABS_Z is not a stick");
        QVERIFY2(m.handle(0, 0, 0).empty(), "a sync event");
        QCOMPARE(m.heldKeys(), QList<int>{});
    }

    void a_repeat_and_a_release_never_seen_pressed_hold_nothing()
    {
        PadMapper m;
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 1)), QStringList{ down(Qt::Key_Return) });
        QVERIFY2(m.handle(EvKey, BtnSouth, 2).empty(), "a kernel repeat is no second press");
        QVERIFY2(m.handle(EvKey, BtnSouth, 1).empty(), "a second press while down is no second hold");
        QVERIFY2(pressed(m.handle(EvKey, BtnSouth, 0)) == QStringList{ up(Qt::Key_Return) }, "one release lets go");
        // Opened with the button held: the release comes without a press.
        QVERIFY2(m.handle(EvKey, BtnEast, 0).empty(), "a release without a press does nothing");
    }

    void hat_axes_press_and_release_in_both_directions()
    {
        PadMapper m;
        QCOMPARE(pressed(m.handle(EvAbs, HatX, -1)), QStringList{ down(Qt::Key_Left) });
        QVERIFY2(pressed(m.handle(EvAbs, HatX, 1)) == (QStringList{ up(Qt::Key_Left), down(Qt::Key_Right) }), "straight across");
        QVERIFY2(pressed(m.handle(EvAbs, HatY, -1)) == QStringList{ down(Qt::Key_Up) }, "a second axis at once");
        QCOMPARE(sorted(m.heldKeys()), sorted({ Qt::Key_Up, Qt::Key_Right }));
        QCOMPARE(pressed(m.handle(EvAbs, HatX, 0)), QStringList{ up(Qt::Key_Right) });
        QCOMPARE(pressed(m.handle(EvAbs, HatY, 1)), (QStringList{ up(Qt::Key_Up), down(Qt::Key_Down) }));
        QCOMPARE(pressed(m.handle(EvAbs, HatY, 0)), QStringList{ up(Qt::Key_Down) });
        QCOMPARE(m.heldKeys(), QList<int>{});
    }

    void stick_presses_at_60_percent_and_lets_go_below_35()
    {
        PadMapper m;
        // Default range -32768..32767 (half range 32767.5, centre -0.5).
        QVERIFY2(m.handle(EvAbs, AbsX, 14000).empty(), "43 % from rest: not pressed");
        QVERIFY2(m.handle(EvAbs, AbsX, 19000).empty(), "58 % from rest: not pressed");
        QVERIFY2(pressed(m.handle(EvAbs, AbsX, 20000)) == QStringList{ down(Qt::Key_Right) }, "61 %: pressed");
        QVERIFY2(m.handle(EvAbs, AbsX, 15000).empty(), "46 %: held (hysteresis)");
        QVERIFY2(m.handle(EvAbs, AbsX, 12000).empty(), "37 %: held (hysteresis)");
        QVERIFY2(pressed(m.handle(EvAbs, AbsX, 10000)) == QStringList{ up(Qt::Key_Right) }, "30 %: released");
        QVERIFY2(m.handle(EvAbs, AbsX, 15000).empty(), "46 % again from rest: not pressed, no chatter");

        QVERIFY2(pressed(m.handle(EvAbs, AbsY, -32000)) == QStringList{ down(Qt::Key_Up) }, "stick up is negative");
        QVERIFY2(pressed(m.handle(EvAbs, AbsY, 32000)) == (QStringList{ up(Qt::Key_Up), down(Qt::Key_Down) }), "flip straight across");
        QCOMPARE(pressed(m.handle(EvAbs, AbsY, 0)), QStringList{ up(Qt::Key_Down) });
        QCOMPARE(pressed(m.handle(EvAbs, AbsX, -25000)), QStringList{ down(Qt::Key_Left) });
        QCOMPARE(pressed(m.handle(EvAbs, AbsX, 0)), QStringList{ up(Qt::Key_Left) });
    }

    void stick_uses_the_range_the_pad_reports()
    {
        PadMapper m;
        m.setAxisRange(AbsX, 0, 255); // an 8-bit stick: centre 127.5
        QVERIFY2(m.handle(EvAbs, AbsX, 128).empty(), "centre");
        QVERIFY2(m.handle(EvAbs, AbsX, 200).empty(), "57 %");
        QVERIFY2(pressed(m.handle(EvAbs, AbsX, 210)) == QStringList{ down(Qt::Key_Right) }, "65 %");
        QVERIFY2(pressed(m.handle(EvAbs, AbsX, 120)) == QStringList{ up(Qt::Key_Right) }, "back at the centre");
    }

    void a_key_two_sources_hold_goes_up_with_the_last()
    {
        PadMapper m;
        QCOMPARE(pressed(m.handle(EvAbs, HatY, 1)), QStringList{ down(Qt::Key_Down) });
        QVERIFY2(m.handle(EvAbs, AbsY, 30000).empty(), "the stick says Down too: still one hold");
        QVERIFY2(m.handle(EvAbs, HatY, 0).empty(), "the hat lets go, the stick still holds");
        QCOMPARE(m.heldKeys(), QList<int>{ Qt::Key_Down });
        QVERIFY2(pressed(m.handle(EvAbs, AbsY, 0)) == QStringList{ up(Qt::Key_Down) }, "the last source lets go");
    }

    void a_vanished_pad_releases_what_it_held()
    {
        PadMapper m;
        m.handle(EvKey, BtnSouth, 1);
        m.handle(EvAbs, HatX, -1);
        m.handle(EvAbs, AbsY, 30000);
        QCOMPARE(m.heldKeys().size(), 3);
        const auto released = m.releaseEverything();
        QCOMPARE(released.size(), size_t(3));
        QVERIFY2(std::none_of(released.begin(), released.end(), [](const PadMapper::KeyEvent &e) { return e.pressed; }),
                 "a release for each");
        QCOMPARE(m.heldKeys(), QList<int>{});
        QVERIFY2(m.releaseEverything().empty(), "nothing left to release");
        QVERIFY2(pressed(m.handle(EvKey, BtnSouth, 1)) == QStringList{ down(Qt::Key_Return) }, "a fresh pad starts clean");
    }

    void a_full_state_read_after_dropped_events_releases_what_is_no_longer_down()
    {
        // SYN_DROPPED: the pad's state is read again and fed as events (PadDevices::resync).
        PadMapper m;
        m.handle(EvKey, BtnSouth, 1);
        m.handle(EvAbs, HatX, -1);
        m.handle(EvAbs, AbsY, 30000);
        m.handle(EvKey, BtnTr, 1);
        // The releases were lost; the state read says South and RB are up, the hat centred, the stick
        // centred, and Start newly down.
        const int state[][3] = { { EvKey, BtnSouth, 0 }, { EvKey, BtnEast, 0 }, { EvKey, BtnStart, 1 }, { EvKey, BtnMode, 0 },
                                 { EvKey, BtnTl, 0 },    { EvKey, BtnTr, 0 },   { EvAbs, HatX, 0 },     { EvAbs, HatY, 0 },
                                 { EvAbs, AbsX, 0 },     { EvAbs, AbsY, 0 } };
        QStringList out;
        for (const auto &e : state)
            out += pressed(m.handle(e[0], e[1], e[2]));
        QCOMPARE(sorted(out), sorted({ up(Qt::Key_Return), up(Qt::Key_Left), up(Qt::Key_Down), up(Qt::Key_PageDown),
                                       down(Qt::Key_Menu) }));
        QCOMPARE(m.heldKeys(), QList<int>{ Qt::Key_Menu });
    }

    // The state read after SYN_DROPPED asks the kernel for PadMapper::Buttons and ::Axes: every button
    // the table maps is among them, or a lost release of it would hold its key for good.
    void the_state_read_covers_every_button_the_table_maps()
    {
        for (int code = 0x100; code < 0x300; ++code) {
            PadMapper m;
            if (m.handle(EvKey, code, 1).empty())
                continue;
            const bool listed = std::find(PadMapper::Buttons.begin(), PadMapper::Buttons.end(), code) != PadMapper::Buttons.end();
            QVERIFY2(listed, qPrintable(QStringLiteral("button 0x%1 is mapped but not read again").arg(code, 0, 16)));
        }
        for (int code : PadMapper::Buttons)
            QVERIFY2(!PadMapper().handle(EvKey, code, 1).empty(), qPrintable(QStringLiteral("0x%1 is read again but not mapped").arg(code, 0, 16)));
        for (int code : PadMapper::Axes) {
            PadMapper m;
            QVERIFY2(!m.handle(EvAbs, code, code == AbsX || code == AbsY ? 32767 : 1).empty(),
                     qPrintable(QStringLiteral("axis 0x%1 is read again but not mapped").arg(code, 0, 16)));
        }
    }

    // ---- PadDevices teardown (a use-after-free once, RUY-410 review of round 1) ----------------

    void stop_reports_every_pad_gone()
    {
        PadDevices devices;
        QSignalSpy gones(&devices, &PadDevices::gone);
        devices.mockPad(5);
        devices.mockPad(6);
        QCOMPARE(devices.padCount(), 2);
        devices.stop();
        QList<int> ids;
        for (const auto &args : gones)
            ids.append(args.at(0).toInt());
        QVERIFY2(sorted(ids) == (QList<int>{ 5, 6 }), "stop() tells who listens");
        QCOMPARE(devices.padCount(), 0);
    }

    // The destructor closes the pads and emits nothing (a listener may be half destroyed: the
    // use-after-free of RUY-410's round 1). A smoke test of the teardown with a pad open, as it was in
    // QML; here the destructor's silence is also observed.
    void destroying_a_device_source_with_a_pad_open_is_safe()
    {
        auto *devices = new PadDevices;
        devices->mockPad(7);
        int gones = 0;
        QObject::connect(devices, &PadDevices::gone, devices, [&gones](int) { ++gones; });
        QPointer<PadDevices> subject(devices);
        devices->deleteLater();
        QTRY_VERIFY2(subject.isNull(), "the object is deleted");
        QCOMPARE(gones, 0);
    }
};

QTEST_GUILESS_MAIN(TestKitPads)
#include "tst_kitpads.moc"
