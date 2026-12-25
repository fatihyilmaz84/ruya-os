#pragma once

#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

// The filter of GameData1's ListEntries, CountEntries, ManageList, CountMove and Move as it goes on the wire: `ids` and `sha1s`
// are `as` (ruya-gamedata refuses another type; `system` is already the `s` a QString is). A QML
// caller's array is a QVariantList, which QtDBus would send as `av`, so the two list keys are
// converted first; any other key is left as it came, and the service refuses an unknown one.
// No QtDBus here, so the conversion is tested on every host (tst_main.cpp, checkGameDataFilter).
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

// The arguments of GameData1.ListEntries as QtDBus marshals them: the wire filter (a{sv}), then
// `offset` and `limit` as `u` (a quint32; an int would go out as `i`, which the service refuses).
// The same conversion is checked on every host (tst_main.cpp, checkGameDataFilter).
inline QVariantList gameDataListArguments(const QVariantMap &filter, quint32 offset, quint32 limit)
{
    return {gameDataWireFilter(filter), QVariant::fromValue(offset), QVariant::fromValue(limit)};
}

// CountMove's values as QML gets them, by the names of the contract.
inline QVariantMap gameDataMoveCount(quint32 entries, quint64 bytes, quint64 need, quint32 away, quint32 readonly, const QString &from)
{
    return {{QStringLiteral("entries"), entries}, {QStringLiteral("bytes"), bytes}, {QStringLiteral("need"), need},
            {QStringLiteral("away"), away}, {QStringLiteral("readonly"), readonly}, {QStringLiteral("from"), from}};
}
