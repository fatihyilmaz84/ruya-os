#include "DrmVblankClock.h"

#include <QGuiApplication>
#include <QScreen>

#include <qpa/qplatformnativeinterface.h>

#include <drm/drm.h>   // the kernel's header, not libdrm's
#include <sys/ioctl.h>

#include <cerrno>

std::optional<VblankClock::Vblank> DrmVblankClock::last()
{
    QPlatformNativeInterface *native = QGuiApplication::platformNativeInterface();
    QScreen *screen = QGuiApplication::primaryScreen();
    if (!native || !screen)
        return std::nullopt;
    // Qt hands both numbers out as pointers; null is "none", so never fd 0.
    const auto fd = qintptr(native->nativeResourceForIntegration("dri_fd"));
    const auto crtc = qintptr(native->nativeResourceForScreen("dri_crtcid", screen));
    if (fd <= 0 || crtc <= 0)
        return std::nullopt;

    drm_crtc_get_sequence request = {};
    request.crtc_id = quint32(crtc);
    int result = 0;
    do {
        result = ioctl(int(fd), DRM_IOCTL_CRTC_GET_SEQUENCE, &request);
    } while (result < 0 && errno == EINTR);
    if (result < 0)
        return std::nullopt;
    return Vblank{request.sequence, request.sequence_ns};
}
