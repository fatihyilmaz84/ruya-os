#pragma once

#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

// An Entry record of GameData1.ListEntries (api/dbus/org.ruyaos.GameData1.xml) as the plain map a
// card or picker reads. The record's nested values are already plain (`hashes` a map of strings,
// `members` a list of { name, size, hashes }: ruya::dbus::plainValue), so this is host-testable
// without QtDBus (tst_main.cpp, checkGameDataEntry).
//
//   id, title, system, region ("" when the service has none)
//   sha1      the primary member's sha1 (the record's hashes.sha1)
//   size      the bytes of ALL members: a set counts once, with its descriptor and every disc
//   discs     how many discs the entry holds (at least 1)
//   available the entry can be opened now; false when the record does not say (it always does)
//   identified whether the entry matched a row of its system's identification table (ListEntries'
//             Entry record carries it, RUY-1767); false: its title is the file's stem and it has
//             no region. An absent key reads as identified, so nothing is flagged that the service
//             did not say
//   missing   the names of the members that cannot be found: ListEntries' Entry record does not
//             carry it (ManageList's does, RUY-1420); absent reads as complete
inline QVariantMap gameDataEntry(const QVariantMap &record)
{
    quint64 size = 0;
    const QVariantList members = record.value(QStringLiteral("members")).toList();
    for (const QVariant &member : members)
        size += member.toMap().value(QStringLiteral("size")).toULongLong();
    return {{QStringLiteral("id"), record.value(QStringLiteral("id")).toString()},
            {QStringLiteral("title"), record.value(QStringLiteral("title")).toString()},
            {QStringLiteral("system"), record.value(QStringLiteral("system")).toString()},
            {QStringLiteral("region"), record.value(QStringLiteral("region")).toString()},
            {QStringLiteral("sha1"),
             record.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString()},
            {QStringLiteral("size"), size},
            {QStringLiteral("discs"), qMax(1, record.value(QStringLiteral("discs")).toInt())},
            {QStringLiteral("available"), record.value(QStringLiteral("available"), false).toBool()},
            {QStringLiteral("missing"), record.value(QStringLiteral("missing")).toStringList()},
            {QStringLiteral("identified"), record.value(QStringLiteral("identified"), true).toBool()}};
}
