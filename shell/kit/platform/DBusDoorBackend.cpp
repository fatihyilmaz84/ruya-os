#include "DBusDoorBackend.h"

#include "DoorFile.h"

#include <QDBusArgument>
#include <QDBusPendingCallWatcher>
#include <QDBusUnixFileDescriptor>
#include <QDBusVariant>
#include <QFile>

using namespace ruya::platform1;

namespace {

// A regular file the service sent (`h`). The descriptor is this process's own copy: it closes with the last
// QDBusUnixFileDescriptor that holds it.
class FdFile final : public DoorFile
{
public:
    explicit FdFile(const QDBusUnixFileDescriptor &fd)
        : m_fd(fd)
    {
    }

    QByteArray read(qint64 most) override
    {
        QFile file;
        if (!m_fd.isValid() || !file.open(m_fd.fileDescriptor(), QIODevice::ReadOnly, QFileDevice::DontCloseHandle)
            || file.isSequential())
            return {};
        return file.read(most);
    }

private:
    const QDBusUnixFileDescriptor m_fd;
};

QVariant plain(const QVariant &value);

// A container of the reply as plain QML values: a{..} a QVariantMap, `as` a QStringList, a struct array
// of the Structs table a list of maps by its field names, any other array or struct a QVariantList, an `h` a
// DoorFilePtr.
QVariant plainArgument(const QDBusArgument &arg)
{
    const QString signature = arg.currentSignature();
    switch (arg.currentType()) {
    case QDBusArgument::MapType: {
        QVariantMap out;
        arg.beginMap();
        while (!arg.atEnd()) {
            arg.beginMapEntry();
            const QString key = plain(arg.asVariant()).toString();
            out.insert(key, plain(arg.asVariant()));
            arg.endMapEntry();
        }
        arg.endMap();
        return out;
    }
    case QDBusArgument::ArrayType: {
        QVariantList items;
        arg.beginArray();
        while (!arg.atEnd())
            items.append(plain(arg.asVariant()));
        arg.endArray();
        if (signature == QLatin1String("as")) {
            QStringList strings;
            for (const QVariant &v : items)
                strings.append(v.toString());
            return strings;
        }
        if (const Struct *s = structOf(signature.mid(1))) {
            const QStringList fields = QString::fromLatin1(s->fields).split(QLatin1Char(' '));
            QVariantList maps;
            for (const QVariant &item : items) {
                const QVariantList values = item.toList();
                QVariantMap map;
                for (qsizetype i = 0; i < fields.size() && i < values.size(); ++i)
                    map.insert(fields.at(i), values.at(i));
                maps.append(map);
            }
            return maps;
        }
        return items;
    }
    case QDBusArgument::StructureType: {
        QVariantList fields;
        arg.beginStructure();
        while (!arg.atEnd())
            fields.append(plain(arg.asVariant()));
        arg.endStructure();
        return fields;
    }
    default:
        return plain(arg.asVariant());
    }
}

QVariant plain(const QVariant &value)
{
    if (value.metaType() == QMetaType::fromType<QDBusArgument>())
        return plainArgument(value.value<QDBusArgument>());
    if (value.metaType() == QMetaType::fromType<QDBusVariant>())
        return plain(value.value<QDBusVariant>().variant());
    if (value.metaType() == QMetaType::fromType<QDBusUnixFileDescriptor>())
        return QVariant::fromValue(DoorFilePtr(std::make_shared<FdFile>(value.value<QDBusUnixFileDescriptor>())));
    return value;
}

// A QML value as the in-argument of `signature` (Platform1Members.h's contractValue already made a JS
// array of strings an `as`): QtDBus marshals a QVariantMap as a{sv} and a QStringList as `as`.
QVariant toDBus(const QString &signature, const QVariant &value)
{
    if (signature == QLatin1String("s"))
        return value.toString();
    if (signature == QLatin1String("u"))
        return QVariant::fromValue(value.toUInt());
    if (signature == QLatin1String("t"))
        return QVariant::fromValue(value.toULongLong());
    if (signature == QLatin1String("b"))
        return value.toBool();
    if (signature == QLatin1String("as"))
        return value.toStringList();
    if (signature == QLatin1String("a{sv}"))
        return value.toMap();
    if (signature == QLatin1String("v"))
        return QVariant::fromValue(QDBusVariant(value));
    return value;
}

} // namespace

DBusDoorBackend::DBusDoorBackend(const char *interface, QObject *parent)
    : DoorBackend(parent)
    , m_interface(interface)
    , m_bus(QDBusConnection::systemBus())
{
    // The signals of this interface the table binds; the service sends them to this connection alone
    // (unicast), so a match by interface and member is enough.
    for (const Member &m : Members) {
        if (m.kind == Kind::Signal && std::strcmp(m.interface, interface) == 0) {
            m_bus.connect(QString::fromLatin1(Service), QString::fromLatin1(ObjectPath), QString::fromLatin1(m.interface),
                          QString::fromLatin1(m.name), this, SLOT(onSignal(QDBusMessage)));
        }
    }
}

void DBusDoorBackend::call(int call, const Member &member, const QVariantList &args)
{
    auto msg = QDBusMessage::createMethodCall(QString::fromLatin1(Service), QString::fromLatin1(ObjectPath),
                                              QString::fromLatin1(member.interface), QString::fromLatin1(member.name));
    const QList<Arg> ins = ruya::platform1::args(member.in);
    QVariantList out;
    for (qsizetype i = 0; i < ins.size(); ++i)
        out.append(toDBus(ins.at(i).signature, args.value(i)));
    msg.setArguments(out);
    auto *watcher = new QDBusPendingCallWatcher(m_bus.asyncCall(msg), this);
    const Member *m = &member;
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, call, m](QDBusPendingCallWatcher *w) {
        w->deleteLater();
        const QDBusMessage answer = w->reply();
        if (answer.type() != QDBusMessage::ReplyMessage || answer.arguments().isEmpty()) {
            // No service on the bus, an error reply: there is no status word, so the XML's "failed".
            qWarning("ruya-platform-binding: %s.%s: %s", m->interface, m->name, qPrintable(answer.errorMessage()));
            reply(call, *m, QStringLiteral("failed"));
            return;
        }
        QVariantList values;
        const QVariantList arguments = answer.arguments();
        for (qsizetype i = 1; i < arguments.size(); ++i)
            values.append(plain(arguments.at(i)));
        reply(call, *m, arguments.at(0).toString(), values);
    });
}

void DBusDoorBackend::onSignal(const QDBusMessage &message)
{
    const QByteArray name = message.member().toLatin1();
    const Member *m = member(m_interface, name.constData());
    if (!m || m->kind != Kind::Signal)
        return;
    QVariantList values;
    for (const QVariant &v : message.arguments())
        values.append(plain(v));
    notify(*m, values);
}
