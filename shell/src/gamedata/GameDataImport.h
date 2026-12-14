#pragma once

#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

// GameData1.Import's `args` as they go on the wire (ADR-048 A16 point 6): `scan` s (a held scan of
// the volume that ended "ok") and `systems` as (the groups to copy: systems.toml ids, "" for the
// entries that need a system). `systems` needs `scan` (the service refuses it alone,
// "invalid-argument"), so without a scan nothing is built: no args is "every group". An empty
// selection leaves `systems` out, a group named twice goes once, "" is kept, and `location`
// (planned, RUY-1420) is never sent. `systems` is a QStringList, so QtDBus sends `as` (a QML
// array would be the `av` the service refuses). No QtDBus here, so the conversion is tested on every
// host (tst_main.cpp, checkGameDataImport).
inline QVariantMap gameDataImportArgs(const QString &scan, const QStringList &systems)
{
    QVariantMap args;
    if (scan.isEmpty())
        return args;
    args.insert(QStringLiteral("scan"), scan);
    QStringList wanted;
    for (const QString &system : systems) {
        if (!wanted.contains(system))
            wanted.append(system);
    }
    if (!wanted.isEmpty())
        args.insert(QStringLiteral("systems"), QVariant::fromValue(wanted));
    return args;
}

// The arguments of GameData1.Import as QtDBus marshals them: volume s, owner s, args a{sv}.
inline QVariantList gameDataImportArguments(const QString &volume, const QString &owner, const QString &scan,
                                            const QStringList &systems)
{
    return {volume, owner, gameDataImportArgs(scan, systems)};
}
