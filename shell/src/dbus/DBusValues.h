#pragma once

#include <QDBusArgument>
#include <QDBusMessage>
#include <QDBusVariant>
#include <QStringList>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

namespace ruya::dbus {

// How long a call that flushes a drive (Eject, AddLocation, Delete) is waited for, beside what else it does: a flush has no
// limit, and D-Bus's own 25 seconds would say "failed" of a slow drive that is still being written.
constexpr int DriveFlushMs = 90000;

// The status string of a reply that carries `arguments` values, or "failed" for an error or a reply
// of the wrong shape (every contract answers its status first).
inline QString statusOf(const QDBusMessage &reply, int arguments)
{
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().size() != arguments)
        return QStringLiteral("failed");
    return reply.arguments().constFirst().toString();
}

// a{sv} as the plain QVariantMap the facades work with.
inline QVariantMap parseDict(const QDBusArgument &arg);

// a{ss} (an Entry record's `hashes`) as a QVariantMap of strings.
inline QVariantMap parseStringMap(const QDBusArgument &arg)
{
    QVariantMap out;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString key;
        QString value;
        arg.beginMapEntry();
        arg >> key >> value;
        arg.endMapEntry();
        out.insert(key, value);
    }
    arg.endMap();
    return out;
}

// a(sta{ss}) (an Entry record's `members`): a list of { name, size, hashes }.
inline QVariantList parseMembers(const QDBusArgument &arg)
{
    QVariantList out;
    arg.beginArray();
    while (!arg.atEnd()) {
        QString name;
        qulonglong size = 0;
        arg.beginStructure();
        arg >> name >> size;
        const QVariantMap hashes = parseStringMap(arg);
        arg.endStructure();
        out.append(QVariantMap{{QStringLiteral("name"), name}, {QStringLiteral("size"), size},
                               {QStringLiteral("hashes"), hashes}});
    }
    arg.endArray();
    return out;
}

// A value of an a{sv}, or of a signal slot's QVariantMap, with the nested D-Bus arguments the
// shell's contracts use turned into plain values: "as" into a QStringList, "a{sv}" into a
// QVariantMap and the two an Entry record has ("a{ss}": hashes, "a(sta{ss})": members). Another
// nested type is left as it came (no contract of the shell sends one).
inline QVariant plainValue(const QVariant &value)
{
    if (!value.canConvert<QDBusArgument>())
        return value;
    const QDBusArgument arg = value.value<QDBusArgument>();
    const QString signature = arg.currentSignature();
    if (signature == QLatin1String("as"))
        return qdbus_cast<QStringList>(arg);
    if (signature == QLatin1String("a{sv}"))
        return parseDict(arg);
    if (signature == QLatin1String("a{ss}"))
        return parseStringMap(arg);
    if (signature == QLatin1String("a(sta{ss})"))
        return parseMembers(arg);
    return value;
}

inline QVariantMap parseDict(const QDBusArgument &arg)
{
    QVariantMap out;
    arg.beginMap();
    while (!arg.atEnd()) {
        QString key;
        QDBusVariant value;
        arg.beginMapEntry();
        arg >> key >> value;
        arg.endMapEntry();
        out.insert(key, plainValue(value.variant()));
    }
    arg.endMap();
    return out;
}

// A QVariantMap a slot received (a{sv}), its nested values plain (plainValue).
inline QVariantMap plainDict(const QVariantMap &dict)
{
    QVariantMap out;
    for (auto it = dict.cbegin(); it != dict.cend(); ++it)
        out.insert(it.key(), plainValue(it.value()));
    return out;
}

// aa{sv}
inline QList<QVariantMap> parseDicts(const QDBusArgument &arg)
{
    QList<QVariantMap> out;
    arg.beginArray();
    while (!arg.atEnd()) {
        out.append(parseDict(arg)); // each element is an a{sv}
    }
    arg.endArray();
    return out;
}

} // namespace ruya::dbus
