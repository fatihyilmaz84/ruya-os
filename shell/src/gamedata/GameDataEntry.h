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
//   memberSha1s  the sha1 of every member, sorted: two entries hold the same files when these are equal,
//             whatever the files are called (ADR-048 A36 point 1); empty when a member has none
//   fileName  how a list of files names the entry: its first member's file name with the extension, without a folder;
//             the title for a set of several discs, and when the record lists no member
//   size      the bytes of ALL members: a set counts once, with its descriptor and every disc
//   discs     how many discs the entry holds (at least 1)
//   available the entry can be opened now; false when the record does not say (it always does)
//   location  where its files are, "internal" or a location's id ("" when the record does not say)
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
    QStringList sha1s;
    for (const QVariant &value : members) {
        const QVariantMap member = value.toMap();
        size += member.value(QStringLiteral("size")).toULongLong();
        const QString sha1 = member.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString();
        if (!sha1.isEmpty())
            sha1s.append(sha1);
    }
    if (sha1s.size() != members.size())
        sha1s.clear();
    sha1s.sort();
    const int discs = qMax(1, record.value(QStringLiteral("discs")).toInt());
    const QString title = record.value(QStringLiteral("title")).toString();
    const QString first = members.value(0).toMap().value(QStringLiteral("name")).toString();
    return {{QStringLiteral("id"), record.value(QStringLiteral("id")).toString()},
            {QStringLiteral("title"), title},
            {QStringLiteral("fileName"), discs > 1 || first.isEmpty() ? title : first.section(QLatin1Char('/'), -1)},
            {QStringLiteral("system"), record.value(QStringLiteral("system")).toString()},
            {QStringLiteral("region"), record.value(QStringLiteral("region")).toString()},
            {QStringLiteral("sha1"),
             record.value(QStringLiteral("hashes")).toMap().value(QStringLiteral("sha1")).toString()},
            {QStringLiteral("memberSha1s"), sha1s},
            {QStringLiteral("size"), size},
            {QStringLiteral("discs"), discs},
            {QStringLiteral("available"), record.value(QStringLiteral("available"), false).toBool()},
            {QStringLiteral("location"), record.value(QStringLiteral("location")).toString()},
            {QStringLiteral("missing"), record.value(QStringLiteral("missing")).toStringList()},
            {QStringLiteral("identified"), record.value(QStringLiteral("identified"), true).toBool()}};
}
