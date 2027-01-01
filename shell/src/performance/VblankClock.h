#pragma once

#include <QtGlobal>
#include <QtPlugin>

#include <optional>

// The screen's vblank clock, as FramePacer reads it (RUY-2559): the kernel's (compositor/DrmVblankClock) or a
// test's. A plain interface, header-only, so RuyaCompositor's clock needs nothing else of this module.
class VblankClock
{
public:
    struct Vblank
    {
        quint64 sequence;   // counts the vblanks
        qint64 ns;          // when it was, on CLOCK_MONOTONIC (FramePacer::nowNs)
    };

    virtual ~VblankClock() = default;

    // The last vblank, or none when the screen has no clock now (any error). GUI thread; one system call.
    virtual std::optional<Vblank> last() = 0;
};

Q_DECLARE_INTERFACE(VblankClock, "org.ruyaos.shell.VblankClock")
