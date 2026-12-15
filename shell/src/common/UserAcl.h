#pragma once

#include <QByteArray>
#include <QString>
#include <QtGlobal>

#include <cstdint>
#include <cstring>

#ifdef Q_OS_LINUX
#include <cerrno>
#include <sys/xattr.h>
#endif

// One Unix user's access to a file or folder of the shell through a POSIX ACL (ADR-023, ADR-015 A2.3):
// the one ACL writer of the shell, used for the per-profile Wayland sockets (compositor/ProfileSockets)
// and the per-profile ui.json folders (src/kithost/KitUiWriter). Header-only, so the compositor's module
// (built only with RUYA_COMPOSITOR) needs no link to the shell's library for it.
//
// The ACL is the kernel's xattr format (linux/posix_acl_xattr.h), written directly so the shell needs no
// libacl: a version word, then entries sorted by tag (and by id within ACL_USER). `xattr()` is pure and
// runs on every host (tst_main.cpp checks its bytes); `set()` is the thin Linux-only call.
namespace UserAcl {

// Permission bits of one entry.
constexpr uint16_t Read = 4, Write = 2, Execute = 1;
constexpr uint16_t ReadWrite = Read | Write;
constexpr uint16_t ReadExecute = Read | Execute;
constexpr uint16_t All = Read | Write | Execute;

// The access ACL of the path itself, or the default ACL a folder hands to what is made in it.
enum class Kind { Access, Default };

namespace detail {
struct Entry
{
    uint16_t tag;
    uint16_t perm;
    uint32_t id;
};
static_assert(sizeof(Entry) == 8, "posix_acl_xattr_entry is 8 bytes");
constexpr uint32_t Version = 2;
constexpr uint16_t UserObj = 0x01, User = 0x02, GroupObj = 0x04, Mask = 0x10, Other = 0x20;
constexpr uint32_t NoId = 0xffffffffu;
}

// The xattr value of: owner `ownerPerm`, user:<uid> `userPerm`, group ---, mask `userPerm`, other ---.
// Nobody but the owner and that one user gets anything, whatever the mode's group and other bits were.
inline QByteArray xattr(uint16_t ownerPerm, uint32_t uid, uint16_t userPerm)
{
    using namespace detail;
    const Entry entries[] = {
        { UserObj, ownerPerm, NoId },
        { User, userPerm, uid },
        { GroupObj, 0, NoId },
        { Mask, userPerm, NoId },
        { Other, 0, NoId },
    };
    QByteArray bytes(int(sizeof(Version) + sizeof(entries)), '\0');
    std::memcpy(bytes.data(), &Version, sizeof(Version));
    std::memcpy(bytes.data() + sizeof(Version), entries, sizeof(entries));
    return bytes;
}

// The xattr's name for `kind`.
inline const char *xattrName(Kind kind)
{
    return kind == Kind::Access ? "system.posix_acl_access" : "system.posix_acl_default";
}

// Sets `kind` on `path` to `value` (an `xattr()`), never through a symbolic link (lsetxattr: the kernel
// refuses an ACL on a link). False with errno on failure; always false where there are no POSIX ACLs.
inline bool set(const QByteArray &path, Kind kind, const QByteArray &value)
{
#ifdef Q_OS_LINUX
    return ::lsetxattr(path.constData(), xattrName(kind), value.constData(), size_t(value.size()), 0) == 0;
#else
    Q_UNUSED(path)
    Q_UNUSED(kind)
    Q_UNUSED(value)
    return false;
#endif
}

// A Unix user name that is safe as one component of a path: not empty, not starting with a dot (so not
// "." or ".."), no slash and no NUL (which would cut the encoded path short, onto another name). The
// shell's profile users are "ruya-<id>" (AppGate::unixUser).
inline bool plainName(const QString &user)
{
    return !user.isEmpty() && !user.startsWith(QLatin1Char('.')) && !user.contains(QLatin1Char('/'))
        && !user.contains(QChar(0));
}

}
