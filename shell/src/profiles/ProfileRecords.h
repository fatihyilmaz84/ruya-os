#pragma once

#include "ProfileId.h"
#include "ProfilesBackend.h"

#include <QVariantMap>

// The roles of Profiles1 (the XML's header).
inline bool isValidRole(const QString &role)
{
    return role == QLatin1String("admin") || role == QLatin1String("standard") || role == QLatin1String("guest");
}

// The Profile records of ListProfiles as DBusProfilesBackend reads them. One without a valid id or role is left out
// (the contract's rule for every reader, as ruya-profiles-client); without has_pin a PIN is asked for. A pure
// function, since QtDBus runs only on Linux (tst_main.cpp).
inline QList<ProfileInfo> profilesOfRecords(const QList<QVariantMap> &records)
{
    QList<ProfileInfo> out;
    for (const QVariantMap &r : records) {
        const auto text = [&r](const char *key) {
            const QVariant v = r.value(QLatin1String(key));
            return v.metaType().id() == QMetaType::QString ? v.toString() : QString();
        };
        const ProfileInfo p{text("id"),    text("name"), text("player_name"),
                            text("avatar"), text("color"), text("role"),
                            r.value(QStringLiteral("has_pin"), true).toBool()};
        if (!validProfileId(p.id) || !isValidRole(p.role)) {
            qWarning("ruya-shell: Profiles1.ListProfiles: a record without a valid id or role is left out");
            continue;
        }
        out.append(p);
    }
    return out;
}
