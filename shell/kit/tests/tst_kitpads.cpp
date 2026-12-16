// RuyaKitPads (ADR-015 A3.3, RUY-1784): the kit's private pad library, tested without QML. PadMapper turns
// one pad's evdev events into the navigation keys of ruya-inputd's Phase 0 table (06 section 8); PadDevices
// is the device source (Linux; here its mock pads only). Moved from the shell's tst_input_emergency.qml
// assertion for assertion when the classes left the shell; the emergency reader's 3 s rule, its pads and the
// Shell stay there. The shoulder buttons joined the table here (RUY-1784): spec 06 section 8. RUY-1788: the
// app's mode of PadDevices (exactly ruya-input/pad1, two of them read none, a node opened once its ACL is set,
// nothing but /dev/input touched) on a played /dev/input (FakePadIo.h), and the mapper's confirm and Guide.
#include "FakePadIo.h"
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

// Counts the log messages equal to `text` while it lives (the others go on to the test's own handler).
class MessageCount
{
public:
    explicit MessageCount(const QString &text)
        : m_text(text)
    {
        s_current = this;
        m_previous = qInstallMessageHandler(&MessageCount::handle);
    }
    ~MessageCount()
    {
        qInstallMessageHandler(m_previous);
        s_current = nullptr;
    }
    int count() const { return m_count; }

private:
    static void handle(QtMsgType type, const QMessageLogContext &context, const QString &message)
    {
        if (s_current && message == s_current->m_text)
            ++s_current->m_count;
        else if (s_current && s_current->m_previous)
            s_current->m_previous(type, context, message);
    }

    static inline MessageCount *s_current = nullptr;
    QString m_text;
    int m_count = 0;
    QtMessageHandler m_previous = nullptr;
};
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

    // An app's reader (RUY-1788): ui.json's seat-1 button decides which of south and east confirms.
    void east_confirms_when_set_and_south_goes_back()
    {
        PadMapper m;
        QCOMPARE(m.confirm(), PadMapper::Confirm::South);   // the shell's, and an app's until ui.json says east
        m.setConfirm(PadMapper::Confirm::East);
        QCOMPARE(pressed(m.handle(EvKey, BtnEast, 1)), QStringList{ down(Qt::Key_Return) });
        QCOMPARE(pressed(m.handle(EvKey, BtnEast, 0)), QStringList{ up(Qt::Key_Return) });
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 1)), QStringList{ down(Qt::Key_Escape) });
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 0)), QStringList{ up(Qt::Key_Escape) });
        m.setConfirm(PadMapper::Confirm::South);
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 1)), QStringList{ down(Qt::Key_Return) });
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 0)), QStringList{ up(Qt::Key_Return) });
    }

    // A change of the confirm button while one is held: its release lets go of the key its press gave (as
    // mapping.rs's Mapper), so no key stays down.
    void a_held_button_releases_its_own_key_after_a_confirm_change()
    {
        PadMapper m;
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 1)), QStringList{ down(Qt::Key_Return) });
        m.setConfirm(PadMapper::Confirm::East);
        QVERIFY2(m.handle(EvKey, BtnSouth, 1).empty(), "a press while down is no second hold");
        QCOMPARE(pressed(m.handle(EvKey, BtnSouth, 0)), QStringList{ up(Qt::Key_Return) });
        QCOMPARE(m.heldKeys(), QList<int>{});
    }

    // BTN_MODE: the shell's emergency Guide (HomePage) by default; nothing with Guide off (an app: Guide is
    // the shell's, ruya-inputd sends it as KEY_HOMEPAGE).
    void guide_is_kept_by_default_and_dropped_when_off()
    {
        PadMapper shell;
        QCOMPARE(shell.guide(), true);
        QCOMPARE(pressed(shell.handle(EvKey, BtnMode, 1)), QStringList{ down(Qt::Key_HomePage) });
        QCOMPARE(pressed(shell.handle(EvKey, BtnMode, 0)), QStringList{ up(Qt::Key_HomePage) });
        PadMapper app;
        app.setGuide(false);
        QVERIFY2(app.handle(EvKey, BtnMode, 1).empty(), "no Guide in an app");
        QCOMPARE(app.heldKeys(), QList<int>{});
        QVERIFY2(app.handle(EvKey, BtnMode, 0).empty(), "nor its release");
        QCOMPARE(pressed(app.handle(EvKey, BtnStart, 1)), QStringList{ down(Qt::Key_Menu) });
    }

    // ---- PadDevices on a played /dev/input (FakePadIo) -------------------------------------------

    // The shell's mode: the joysticks it may open, never ruya-input's own devices; the same open flags.
    void shell_mode_reads_physical_pads_and_never_a_virtual_one()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event2"), "usb-0000:00:14.0-2/input0");
        io.addNode(QStringLiteral("/dev/input/event3"), "ruya-input/pad1");
        io.addNode(QStringLiteral("/dev/input/event4"), "bluetooth-pad", EACCES);
        PadDevices devices(PadDevices::Mode::Shell, &io);
        QSignalSpy events(&devices, &PadDevices::padEvent);
        devices.start();
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.fdsOf(QStringLiteral("/dev/input/event2")).size(), 1);
        QCOMPARE(io.openCount(), 1);
        io.send(QStringLiteral("/dev/input/event2"), EvKey, BtnSouth, 1);
        QCOMPARE(events.count(), 1);
        QVERIFY2(io.calls().contains(QStringLiteral("isJoystick /dev/input/event2")), "udev's tag decides in the shell");
    }

    // App mode reads exactly ruya-input/pad1: not pad10, not pad1x, not pad0, not a physical pad.
    void app_mode_reads_exactly_pad1()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event1"), "ruya-input/pad10");
        io.addNode(QStringLiteral("/dev/input/event2"), "ruya-input/pad1x");
        io.addNode(QStringLiteral("/dev/input/event3"), "ruya-input/pad0");
        io.addNode(QStringLiteral("/dev/input/event4"), "usb-0000:00:14.0-2/input0");
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1");
        io.addNode(QStringLiteral("/dev/input/event6"), "ruya-input/pad2");
        PadDevices devices(PadDevices::Mode::App, &io);
        QSignalSpy events(&devices, &PadDevices::padEvent);
        devices.start();
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.openCount(), 1);
        QCOMPARE(io.fdsOf(QStringLiteral("/dev/input/event5")).size(), 1);
        io.send(QStringLiteral("/dev/input/event5"), EvKey, BtnSouth, 1);
        QCOMPARE(events.count(), 1);
        QCOMPARE(io.watchedFolder(), QStringLiteral("/dev/input"));
    }

    // Every open asks O_RDONLY | O_NONBLOCK | O_CLOEXEC (the kernel's numbers), in both modes: never a write.
    void every_node_opens_read_only_non_blocking_close_on_exec()
    {
        QCOMPARE(PadDevices::OpenFlags, 0 | 04000 | 02000000);
        for (const auto mode : { PadDevices::Mode::Shell, PadDevices::Mode::App }) {
            FakePadIo io;
            io.addNode(QStringLiteral("/dev/input/event1"), "ruya-input/pad1");
            io.addNode(QStringLiteral("/dev/input/event2"), "usb-pad");
            PadDevices devices(mode, &io);
            devices.start();
            int opens = 0;
            for (const QString &call : io.calls()) {
                if (!call.startsWith(QLatin1String("open ")))
                    continue;
                ++opens;
                const int flags = call.section(QLatin1Char(' '), 2).toInt();
                QCOMPARE(flags, PadDevices::OpenFlags);
                QCOMPARE(flags & PadIo::OpenAccessMask, PadIo::OpenReadOnly);
            }
            QVERIFY(opens > 0);
        }
    }

    // Two openable pad1 nodes: none is read (the open one is reported gone, so its keys go up), one log line
    // per such state, and the decision is made again at the next change; one going away leaves the other read.
    void two_pad1_nodes_read_none_and_one_going_away_leaves_one()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1");
        PadDevices devices(PadDevices::Mode::App, &io);
        QSignalSpy gones(&devices, &PadDevices::gone);
        devices.start();
        QCOMPARE(devices.padCount(), 1);

        MessageCount conflicts(QStringLiteral("ruya-apphost: two ruya-input/pad1 nodes; reading none"));
        io.addNode(QStringLiteral("/dev/input/event9"), "ruya-input/pad1");
        io.folderChanged();
        QCOMPARE(devices.padCount(), 0);
        QCOMPARE(io.openCount(), 0);
        QCOMPARE(gones.count(), 1);
        QCOMPARE(conflicts.count(), 1);
        io.folderChanged();   // still two: nothing read, nothing logged again
        QCOMPARE(devices.padCount(), 0);
        QCOMPARE(io.openCount(), 0);
        QCOMPARE(conflicts.count(), 1);

        io.removeNode(QStringLiteral("/dev/input/event5"));
        io.folderChanged();
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.fdsOf(QStringLiteral("/dev/input/event9")).size(), 1);
        // Two again later: a new state, a new line.
        io.addNode(QStringLiteral("/dev/input/event11"), "ruya-input/pad1");
        io.folderChanged();
        QCOMPARE(devices.padCount(), 0);
        QCOMPARE(conflicts.count(), 2);
    }

    // No fallback: with no pad1 nothing is read, whatever other pads the profile may open.
    void no_pad1_reads_no_other_pad()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event6"), "ruya-input/pad2");
        io.addNode(QStringLiteral("/dev/input/event7"), "ruya-input/pad3");
        io.addNode(QStringLiteral("/dev/input/event8"), "usb-0000:00:14.0-2/input0");
        PadDevices devices(PadDevices::Mode::App, &io);
        devices.start();
        QCOMPARE(devices.padCount(), 0);
        QCOMPARE(io.openCount(), 0);
        io.removeNode(QStringLiteral("/dev/input/event6"));   // seat 1 left, nothing moves up
        io.folderChanged();
        QCOMPARE(devices.padCount(), 0);
        io.addNode(QStringLiteral("/dev/input/event12"), "ruya-input/pad1");
        io.folderChanged();
        QCOMPARE(devices.padCount(), 1);
    }

    // A node seen before its ACL (EACCES) is tried again at the folder's next change (the ACL set is one).
    void a_node_first_unreadable_is_opened_once_readable()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1", EACCES);
        PadDevices devices(PadDevices::Mode::App, &io);
        devices.start();
        QCOMPARE(devices.padCount(), 0);
        io.setOpenError(QStringLiteral("/dev/input/event5"), 0);   // the ACL arrives: inotify's IN_ATTRIB
        io.folderChanged();
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.fdsOf(QStringLiteral("/dev/input/event5")).size(), 1);
    }

    // A read that fails with ENODEV drops the pad (gone) and, in an app, looks again at once: the pad made
    // again under another node is read without waiting for the folder's event.
    void enodev_drops_the_pad_and_the_app_takes_the_new_one()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1");
        PadDevices devices(PadDevices::Mode::App, &io);
        QSignalSpy gones(&devices, &PadDevices::gone);
        QSignalSpy events(&devices, &PadDevices::padEvent);
        devices.start();
        io.removeNode(QStringLiteral("/dev/input/event5"));
        io.addNode(QStringLiteral("/dev/input/event13"), "ruya-input/pad1");
        io.readyAll(QStringLiteral("/dev/input/event5"));
        QCOMPARE(gones.count(), 1);
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.openCount(), 1);
        io.send(QStringLiteral("/dev/input/event13"), EvKey, BtnSouth, 1);
        QCOMPARE(events.count(), 1);
    }

    // The pads made again (an app switch): the folder's event can come before the held node's read fails. The
    // held node that is no longer listed is dropped first, so the new pad1 is read and no conflict is logged.
    void a_held_node_no_longer_listed_is_dropped_before_counting()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1");
        PadDevices devices(PadDevices::Mode::App, &io);
        QSignalSpy gones(&devices, &PadDevices::gone);
        QSignalSpy events(&devices, &PadDevices::padEvent);
        devices.start();
        QCOMPARE(devices.padCount(), 1);
        MessageCount conflicts(QStringLiteral("ruya-apphost: two ruya-input/pad1 nodes; reading none"));
        io.removeNode(QStringLiteral("/dev/input/event5"));
        io.addNode(QStringLiteral("/dev/input/event13"), "ruya-input/pad1");
        io.folderChanged();   // no readiness of event5 first: its ENODEV has not been read
        QCOMPARE(gones.count(), 1);
        QCOMPARE(conflicts.count(), 0);
        QCOMPARE(devices.padCount(), 1);
        QCOMPARE(io.openCount(), 1);
        QCOMPARE(io.fdsOf(QStringLiteral("/dev/input/event13")).size(), 1);
        io.send(QStringLiteral("/dev/input/event13"), EvKey, BtnSouth, 1);
        QCOMPARE(events.count(), 1);
    }

    // The app's reader touches /dev/input and nothing else: no /sys, no /run (udev's database, ruya-input's
    // markers), whatever happens.
    void app_mode_touches_nothing_but_dev_input()
    {
        FakePadIo io;
        io.addNode(QStringLiteral("/dev/input/event5"), "ruya-input/pad1", EACCES);
        io.addNode(QStringLiteral("/dev/input/event6"), "ruya-input/pad2");
        PadDevices devices(PadDevices::Mode::App, &io);
        devices.start();
        io.setOpenError(QStringLiteral("/dev/input/event5"), 0);
        io.folderChanged();
        io.addNode(QStringLiteral("/dev/input/event7"), "ruya-input/pad1");
        io.folderChanged();
        io.removeNode(QStringLiteral("/dev/input/event5"));
        io.folderChanged();
        io.readyAll(QStringLiteral("/dev/input/event7"));
        devices.stop();
        const QStringList calls = io.calls();
        QVERIFY(!calls.isEmpty());
        for (const QString &call : calls) {
            QVERIFY2(!call.startsWith(QLatin1String("isJoystick")), qPrintable(call + ": udev's database is /run"));
            const QString path = call.section(QLatin1Char(' '), 1, 1);
            if (path.startsWith(QLatin1Char('/')))
                QVERIFY2(path == QLatin1String("/dev/input") || path.startsWith(QLatin1String("/dev/input/")), qPrintable(call));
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
