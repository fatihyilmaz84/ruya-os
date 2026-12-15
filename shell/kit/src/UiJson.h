#pragma once

// Where the console's kit settings for apps live (ADR-015 A2.3; docs/specs/schemas/ui-v1.json), one copy for
// both halves: the shell's writer (KitUiWriter, shell/src/kithost) and the app host's reader (KitUiReader,
// shell/kit/apphost). Header-only. Experimental (ADR-022): apps read the file only through the kit.
namespace RuyaKit::UiJson {

// The folder that holds one folder per profile user, named as the user ("ruya-<id>").
inline constexpr char Directory[] = "/run/ruya-ui";
// The file in a user's folder, replaced whole by a rename.
inline constexpr char FileName[] = "ui.json";
// The writer's temporary file beside it; the dot keeps a reader off it.
inline constexpr char TempName[] = ".ui.json.tmp";
// The schema version this kit writes and reads.
inline constexpr int Version = 1;

}
