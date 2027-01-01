#pragma once

#include "VblankClock.h"

#include <QObject>
#include <QQmlEngine>

// The kernel's vblank clock of the screen the shell is on, for FramePacer (ADR-075 point 2, RUY-2559):
// DRM_IOCTL_CRTC_GET_SEQUENCE on the DRM fd and CRTC of Qt's eglfs_kms. It reads and nothing more: the fd is
// Qt's (never closed here, no flip, no event read from it). Every error is "no clock": another platform plugin,
// a CRTC that is off, a driver without vblanks.
class DrmVblankClock : public QObject, public VblankClock
{
    Q_OBJECT
    Q_INTERFACES(VblankClock)
    QML_ELEMENT

public:
    using QObject::QObject;

    std::optional<Vblank> last() override;
};
