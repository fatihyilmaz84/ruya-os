#pragma once

#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <optional>

// GameData1.Import's `args` as the shell sends them (ADR-048 A16 point 6): `scan` s (a held scan of
// the volume that ended "ok") and `systems` as (the groups to copy: systems.toml ids, "" for the
// entries that need a system). The shell always imports what a scan previewed and the groups the
// player chose, so both are required: without a scan, or with no group chosen, there are no args
// (std::nullopt) and the backends answer "invalid-argument" without sending anything. Sending
// `{scan}` alone, or no args, would mean "every group" to the service, which the player never chose.
// A group named twice goes once, "" is kept, and `location` (planned, RUY-1420) is never sent.
// `systems` is a QStringList, so QtDBus sends `as` (a QML array would be the `av` the service
// refuses). No QtDBus here, so the conversion is tested on every host (tst_main.cpp,
// checkGameDataImport).
inline std::optional<QVariantMap> gameDataImportArgs(const QString &scan, const QStringList &systems)
{
    QStringList wanted;
    for (const QString &system : systems) {
        if (!wanted.contains(system))
            wanted.append(system);
    }
    if (scan.isEmpty() || wanted.isEmpty())
        return std::nullopt;
    return QVariantMap{{QStringLiteral("scan"), scan}, {QStringLiteral("systems"), QVariant::fromValue(wanted)}};
}

// The arguments of GameData1.Import as QtDBus marshals them: volume s, owner s, args a{sv}; empty
// when gameDataImportArgs refuses (nothing is sent).
inline QVariantList gameDataImportArguments(const QString &volume, const QString &owner, const QString &scan,
                                            const QStringList &systems)
{
    const auto args = gameDataImportArgs(scan, systems);
    if (!args)
        return {};
    return {volume, owner, *args};
}
