#pragma once

// Where the console's kit settings for apps live (ADR-015 A2.3; docs/specs/schemas/ui-v1.json), one copy for
// both halves: the shell's writer (KitUiWriter, shell/src/kithost) and the app host's reader (KitUiReader,
// shell/kit/apphost). Header-only. Experimental (ADR-022): apps read the file only through the kit.

#include <QChar>
#include <QString>

namespace RuyaKit::UiJson {

// The folder that holds one folder per profile user, named as the user ("ruya-<id>").
inline constexpr char Directory[] = "/run/ruya-ui";
// The file in a user's folder, replaced whole by a rename.
inline constexpr char FileName[] = "ui.json";
// The writer's temporary file beside it; the dot keeps a reader off it.
inline constexpr char TempName[] = ".ui.json.tmp";
// The schema version this kit writes and reads.
inline constexpr int Version = 1;

// A Unix user name that is safe as one component of a path, so its folder can only be one directly under
// Directory: not empty, not starting with a dot (so not "." or ".."), no slash or backslash, and no NUL
// (which would cut the encoded path short, onto another name). The one rule for the writer's folders, the
// shell's per-profile sockets (UserAcl::plainName) and the app host's reader; the profile users are
// "ruya-<id>" (AppGate::unixUser).
inline bool plainName(const QString &user)
{
    return !user.isEmpty() && !user.startsWith(QLatin1Char('.')) && !user.contains(QLatin1Char('/'))
        && !user.contains(QLatin1Char('\\')) && !user.contains(QChar(0));
}

}
