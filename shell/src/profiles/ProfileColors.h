#pragma once

#include <QCoreApplication>
#include <QString>

#include <algorithm>
#include <iterator>

// The ten profile colours (04 section 5.19): the id a profile stores, the value the shell draws and
// the spoken name, in the order of the image's catalogue (looks.toml). The same on every theme.
// services/ruya-looks/tests/image.rs fails when the ids and values here and in the catalogue differ.
namespace ruya {
struct ProfileColor
{
    const char *id;
    const char *value;
    const char *name; // spoken: the source text of the context "ProfileColors"
};

inline constexpr ProfileColor ProfileColors[] = {
    {"red", "#c8372b", QT_TRANSLATE_NOOP("ProfileColors", "Red")},
    {"orange", "#b5500a", QT_TRANSLATE_NOOP("ProfileColors", "Orange")},
    {"gold", "#8a6a00", QT_TRANSLATE_NOOP("ProfileColors", "Gold")},
    {"green", "#2e7d3a", QT_TRANSLATE_NOOP("ProfileColors", "Green")},
    {"teal", "#0f7a76", QT_TRANSLATE_NOOP("ProfileColors", "Teal")},
    {"sky", "#1974ad", QT_TRANSLATE_NOOP("ProfileColors", "Sky blue")},
    {"blue", "#3a5bd9", QT_TRANSLATE_NOOP("ProfileColors", "Blue")},
    {"violet", "#8a4ccf", QT_TRANSLATE_NOOP("ProfileColors", "Violet")},
    {"pink", "#c2337f", QT_TRANSLATE_NOOP("ProfileColors", "Pink")},
    {"brown", "#86583f", QT_TRANSLATE_NOOP("ProfileColors", "Brown")},
};

inline bool isProfileColor(const QString &id)
{
    return std::any_of(std::begin(ProfileColors), std::end(ProfileColors),
                       [&](const ProfileColor &c) { return id == QLatin1String(c.id); });
}

// "#rrggbb" of a colour id; the first colour for an id that is none (the service's own rule for a stored one).
inline QString profileColorValue(const QString &id)
{
    const auto *found = std::find_if(std::begin(ProfileColors), std::end(ProfileColors),
                                     [&](const ProfileColor &c) { return id == QLatin1String(c.id); });
    return QString::fromLatin1((found == std::end(ProfileColors) ? std::begin(ProfileColors) : found)->value);
}
} // namespace ruya
