#pragma once

#include <QString>

#include <algorithm>
#include <iterator>

// The ten profile colours (04 section 5.19): the id a profile stores and the value the shell draws, in the
// order of the image's catalogue (looks.toml). The same on every theme. services/ruya-looks/tests/image.rs
// fails when this table and the catalogue differ.
namespace ruya {
struct ProfileColor
{
    const char *id;
    const char *value;
};

inline constexpr ProfileColor ProfileColors[] = {
    {"red", "#c8372b"},
    {"orange", "#b5500a"},
    {"gold", "#8a6a00"},
    {"green", "#2e7d3a"},
    {"teal", "#0f7a76"},
    {"sky", "#1974ad"},
    {"blue", "#3a5bd9"},
    {"violet", "#8a4ccf"},
    {"pink", "#c2337f"},
    {"brown", "#86583f"},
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
