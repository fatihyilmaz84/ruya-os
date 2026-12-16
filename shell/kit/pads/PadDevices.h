#pragma once

#include "PadIo.h"

#include <QHash>
#include <QObject>
#include <QSet>
#include <QString>
#include <QTimer>

#include <memory>

// The pads a reader reads itself, in one of two modes (06 sections 3 and 8, ADR-015 A3.3). It only reads:
// every node is opened O_RDONLY | O_NONBLOCK | O_CLOEXEC, never written to and never grabbed, so a game
// that has one is not disturbed. A node whose read fails (ENODEV: it vanished) is dropped and reported gone.
//
// Shell mode (the shell's emergency reader, RUY-410): every /dev/input/event* node udev tags
// ID_INPUT_JOYSTICK that the shell may open (logind's ACL gives ruya-shell the physical pads; ruya-input's
// virtual pads are 0600 for the profile user, so they never open). While started it looks for new nodes
// every second, so a pad plugged in or paired during the outage works too. ruya-input's own virtual devices
// (EVIOCGPHYS "ruya-input/...") are never read.
//
// App mode (a first-party UI app, the app host's PadKeys, RUY-1788): exactly one node, the one whose
// EVIOCGPHYS is "ruya-input/pad1" (seat 1's virtual pad; "ruya-input/pad10", "ruya-input/pad1x" are not
// it), and no other pad, ever. It never reads /sys, /run/udev or /run/ruya-input (the sandbox has no
// /run/udev, and a marker would prove nothing: A3.3 amendment, pad input carries the profile's authority).
// It watches /dev/input and decides again at each change: a node created, removed or given its ACL (a node
// that did not open yet, EACCES before its ACL, is tried again then), and the pads made again after an app
// switch or a lock. Two or more openable pad1 nodes: it reads none (each open one is reported gone, so the
// keys it held are released), logs `two ruya-input/pad1 nodes; reading none` once per such state, and
// decides again at the next change; when only one is left it reads that one.
//
// Linux only: on other hosts the platform has no PadIo and start() finds nothing; a test gives its own.
// Kit-private C++ (the RuyaKitPads library, ADR-015 A3.3): no QML type, not RuyaKit's API; the shell's
// emergency reader links it, and the app host (shell/kit/apphost, A4).
class PadDevices : public QObject
{
    Q_OBJECT

public:
    enum class Mode { Shell, App };

    // The folder of the event nodes.
    static constexpr char InputDir[] = "/dev/input";
    // The only node an app reads (exact match).
    static constexpr char AppPadPhys[] = "ruya-input/pad1";
    // How every node is opened: read-only, non-blocking, closed on exec (PadIo's kernel numbers).
    static constexpr int OpenFlags = PadIo::OpenReadOnly | PadIo::OpenNonBlock | PadIo::OpenCloseOnExec;

    // Shell mode on the platform's system calls.
    explicit PadDevices(QObject *parent = nullptr);
    // `io`: the system calls (a test's; the caller keeps it alive longer than this), or null for the platform's.
    PadDevices(Mode mode, PadIo *io, QObject *parent = nullptr);
    ~PadDevices() override;

    void start();
    // Closes every pad (each is reported gone).
    void stop();
    // Tests: a pad with no device behind it, so stop() and the destructor have one to close.
    void mockPad(int id);
    int padCount() const { return static_cast<int>(m_pads.size()); }
    bool started() const { return m_started; }
    Mode mode() const { return m_mode; }

signals:
    // A pad's stick range, sent before its first event (ABS_X = 0, ABS_Y = 1).
    void axisRange(int pad, int code, int minimum, int maximum);
    // An EV_KEY or EV_ABS event, as the kernel sent it.
    void padEvent(int pad, int type, int code, int value);
    void gone(int pad);

private:
    struct Pad;

    void scan();
    void scanShell();
    void scanApp();
    void adopt(const QString &path, int fd);
    void readFrom(int fd);
    void lost(Pad *pad);
    void drop(Pad *pad, bool report = true);
    void closeAll(bool report);
    void resync(Pad *pad);

    Mode m_mode = Mode::Shell;
    std::unique_ptr<PadIo> m_ownIo;   // the platform's, when none was given
    PadIo *m_io = nullptr;
    bool m_started = false;
    QHash<QString, Pad *> m_pads;
    // Shell mode: nodes that are not ours to read (ruya-input's own virtual devices), not opened again.
    QSet<QString> m_ignored;
    // App mode: two or more pad1 nodes were seen at the last decision (logged once).
    bool m_conflict = false;
    QTimer m_timer;
    int m_nextId = 1;
};
