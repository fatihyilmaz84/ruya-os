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

// The bounds of ui-v1's values beyond its 64 KiB cap (RUY-1803): one rule, written here and nowhere else. The
// schema (docs/specs/schemas/ui-v1.json: uiScale.maximum, theme.maxLength, language.maxLength and .pattern)
// states the same numbers and tst_kit_ui_json.qml compares them with these; ThemeSource's setters, which every
// provider goes through (the shell's, the app host's), apply them, so a value outside is never shown and the
// shell's writer, which reads ThemeSource, never writes one. A value outside these bounds is IGNORED: the field
// takes its default (the safe area, which has its own range, is clamped into it, as before).
//
// The largest UI size factor: 2 is the shell's biggest choice (Display: 200 %); 4 leaves room for a TV
// that scales, and keeps a hostile 1e300 off the layout.
inline constexpr double MaxUiScale = 4.0;
// The longest theme key (Themes.qml's keys are a dozen letters) and the longest language tag (BCP47's
// practical limit, RFC 5646 section 4.4.1).
inline constexpr int MaxThemeLength = 64;
inline constexpr int MaxLanguageLength = 35;
// The schema's pattern for `language`: ASCII letters, digits and '-' only (a BCP47-like tag; `language` feeds
// QLocale and QTranslator::load("ruyakit_<language>"), so no '/', '.', '_' or space gets into a file name).
inline constexpr char LanguagePattern[] = "^[A-Za-z0-9-]+$";

inline bool validTheme(const QString &theme)
{
    return !theme.isEmpty() && theme.size() <= MaxThemeLength;
}

inline bool validLanguage(const QString &language)
{
    if (language.isEmpty() || language.size() > MaxLanguageLength)
        return false;
    for (const QChar c : language) {
        const char16_t u = c.unicode();
        const bool alnum = (u >= u'a' && u <= u'z') || (u >= u'A' && u <= u'Z') || (u >= u'0' && u <= u'9');
        if (!alnum && u != u'-')
            return false;
    }
    return true;
}

}
