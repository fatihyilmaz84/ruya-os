#pragma once

#include <QCoreApplication>
#include <QString>
#include <QUrl>

#include <algorithm>
#include <iterator>

// The avatar pictures a person can choose (04 section 5.19): the id a profile stores and the spoken name, in the
// order of the image's catalogue (looks.toml). services/ruya-looks/tests/image.rs fails when this table, the
// catalogue or the Turkish names in i18n/ruyashell_tr.ts differ. The picture is avatars/<id>.png in the looks
// folder: RUYA_LOOKS_DIR if set, the image's /usr/share/ruyaos/looks on Linux, else the repository's copy.
namespace ruya {
struct ProfileAvatar
{
    const char *id;
    const char *name; // the source text of the context "Avatars"
};

inline constexpr ProfileAvatar ProfileAvatars[] = {
    {"fox", QT_TRANSLATE_NOOP("Avatars", "Fox")},
    {"cat", QT_TRANSLATE_NOOP("Avatars", "Cat")},
    {"dog", QT_TRANSLATE_NOOP("Avatars", "Dog")},
    {"rabbit", QT_TRANSLATE_NOOP("Avatars", "Rabbit")},
    {"elephant", QT_TRANSLATE_NOOP("Avatars", "Elephant")},
    {"giraffe", QT_TRANSLATE_NOOP("Avatars", "Giraffe")},
    {"whale", QT_TRANSLATE_NOOP("Avatars", "Whale")},
    {"octopus", QT_TRANSLATE_NOOP("Avatars", "Octopus")},
    {"turtle", QT_TRANSLATE_NOOP("Avatars", "Turtle")},
    {"bee", QT_TRANSLATE_NOOP("Avatars", "Bee")},
    {"butterfly", QT_TRANSLATE_NOOP("Avatars", "Butterfly")},
    {"squirrel", QT_TRANSLATE_NOOP("Avatars", "Squirrel")},
    {"mountain", QT_TRANSLATE_NOOP("Avatars", "Mountain")},
    {"cactus", QT_TRANSLATE_NOOP("Avatars", "Cactus")},
    {"tulip", QT_TRANSLATE_NOOP("Avatars", "Tulip")},
    {"sunflower", QT_TRANSLATE_NOOP("Avatars", "Sunflower")},
    {"tree", QT_TRANSLATE_NOOP("Avatars", "Tree")},
    {"cloud", QT_TRANSLATE_NOOP("Avatars", "Cloud")},
    {"planet", QT_TRANSLATE_NOOP("Avatars", "Planet")},
    {"wave", QT_TRANSLATE_NOOP("Avatars", "Wave")},
    {"snowflake", QT_TRANSLATE_NOOP("Avatars", "Snowflake")},
    {"robot", QT_TRANSLATE_NOOP("Avatars", "Robot")},
    {"rocket", QT_TRANSLATE_NOOP("Avatars", "Rocket")},
    {"sailing_boat", QT_TRANSLATE_NOOP("Avatars", "Sailing boat")},
    {"balloon", QT_TRANSLATE_NOOP("Avatars", "Hot-air balloon")},
    {"bicycle", QT_TRANSLATE_NOOP("Avatars", "Bicycle")},
    {"train", QT_TRANSLATE_NOOP("Avatars", "Train")},
    {"kite", QT_TRANSLATE_NOOP("Avatars", "Kite")},
    {"guitar", QT_TRANSLATE_NOOP("Avatars", "Guitar")},
    {"headphones", QT_TRANSLATE_NOOP("Avatars", "Headphones")},
    {"lighthouse", QT_TRANSLATE_NOOP("Avatars", "Lighthouse")},
    {"ice_cream", QT_TRANSLATE_NOOP("Avatars", "Ice cream")},
    {"tea_glass", QT_TRANSLATE_NOOP("Avatars", "Tea glass")},
};

inline QString looksDirectory()
{
    const QString fixed = qEnvironmentVariable("RUYA_LOOKS_DIR");
    if (!fixed.isEmpty())
        return fixed;
#ifdef Q_OS_LINUX
    return QStringLiteral("/usr/share/ruyaos/looks");
#else
    return QStringLiteral(RUYA_LOOKS_SOURCE_DIR);
#endif
}

// The URL of an avatar's picture; "" for no avatar and for an id that is none (the letter is drawn).
inline QString profileAvatarPicture(const QString &id)
{
    const bool known = std::any_of(std::begin(ProfileAvatars), std::end(ProfileAvatars),
                                   [&](const ProfileAvatar &a) { return id == QLatin1String(a.id); });
    if (!known)
        return {};
    return QUrl::fromLocalFile(looksDirectory() + QStringLiteral("/avatars/") + id + QStringLiteral(".png")).toString();
}
} // namespace ruya
