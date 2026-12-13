#pragma once

#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantMap>

// The filter of GameData1's ListEntries and CountEntries as it goes on the wire: `ids` and `sha1s`
// are `as` (ruya-gamedata refuses another type; `system` is already the `s` a QString is). A QML
// caller's array is a QVariantList, which QtDBus would send as `av`, so the two list keys are
// converted first; any other key is left as it came, and the service refuses an unknown one.
// No QtDBus here,
// so the conversion is tested on every host (tst_main.cpp, checkGameDataFilter).
inline QVariantMap gameDataWireFilter(const QVariantMap &filter)
{
    QVariantMap out;
    for (auto it = filter.cbegin(); it != filter.cend(); ++it) {
        if (it.key() == QLatin1String("ids") || it.key() == QLatin1String("sha1s"))
            out.insert(it.key(), QVariant::fromValue(it.value().toStringList()));
        else
            out.insert(it.key(), it.value());
    }
    return out;
}
