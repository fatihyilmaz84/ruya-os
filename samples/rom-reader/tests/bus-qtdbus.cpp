// SPDX-License-Identifier: CC0-1.0
//
// OpenRom through QtDBus, which reads its messages with libdbus and so takes at most 16 fds in one
// until the app raises that (docs/developers/roms.md, "How many fds your connection takes"):
//
//     bus-qtdbus <entry id>      asks with 16, then raises the limit and asks with 128
//
// One line per call: "OpenRom <max_fds>: <status>, <n> fds", or "<error name>".
#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusUnixFileDescriptor>

#include <cstdio>

#include <dbus/dbus.h>

// The raise, on the connection that will call OpenRom, before the call. Link with libdbus (dbus-1).
static void takeLargeSets(const QDBusConnection &bus)
{
    dbus_connection_set_max_message_unix_fds(static_cast<DBusConnection *>(bus.internalPointer()), 128);
}

static void openRom(const QDBusConnection &bus, const QString &id, uint maxFds)
{
    QDBusMessage call = QDBusMessage::createMethodCall(QStringLiteral("org.ruyaos.Platform1"), QStringLiteral("/org/ruyaos/Platform1"),
                                                       QStringLiteral("org.ruyaos.Platform1.Roms"), QStringLiteral("OpenRom"));
    call << id << maxFds;
    // The timeout is no protection: with 128 and no raise, a larger set's reply hangs this call for good (too-many-fds, with 16, returns).
    const QDBusMessage reply = bus.call(call, QDBus::Block, 5000);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().size() != 2) {
        std::printf("OpenRom %u: %s\n", maxFds, qPrintable(reply.errorName()));
        return;
    }
    int fds = 0;
    const auto members = reply.arguments().at(1).value<QDBusArgument>();
    for (members.beginArray(); !members.atEnd();) {
        QString name;
        QDBusUnixFileDescriptor fd;
        members.beginStructure();
        members >> name >> fd;
        members.endStructure();
        fds += fd.isValid() ? 1 : 0;
    }
    members.endArray();
    std::printf("OpenRom %u: %s, %d fds\n", maxFds, qPrintable(reply.arguments().at(0).toString()), fds);
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    const QDBusConnection bus = QDBusConnection::systemBus();
    if (argc != 2 || !bus.isConnected()) {
        std::fprintf(stderr, argc != 2 ? "usage: bus-qtdbus <entry id>\n" : "no bus\n");
        return 1;
    }
    const QString id = QString::fromLatin1(argv[1]);
    openRom(bus, id, 16);
    takeLargeSets(bus);
    openRom(bus, id, 128);
    std::printf("on the bus: %s\n", bus.isConnected() ? "yes" : "no");
    return 0;
}
