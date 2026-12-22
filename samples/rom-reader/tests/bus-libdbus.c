/* SPDX-License-Identifier: CC0-1.0
 *
 * OpenRom through libdbus, whose connections take at most 16 fds in one message until the app
 * raises that (docs/developers/roms.md, "How many fds your connection takes"):
 *
 *     bus-libdbus <entry id>     asks with 16, then raises the limit and asks with 128
 *     bus-libdbus <entry id> cut asks with 128 without raising it: what an app must not do
 *
 * One line per call: "OpenRom <max_fds>: <status>, <n> fds", or "<error name>". */
#include <dbus/dbus.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

/* The raise, on the connection that will call OpenRom, before the call. */
static void take_large_sets(DBusConnection *connection)
{
    dbus_connection_set_max_message_unix_fds(connection, 128);
}

/* The fds of the reply's a(sh), each closed: how many there were. */
static int count_fds(DBusMessageIter *reply)
{
    DBusMessageIter list, member;
    int n = 0;

    for (dbus_message_iter_recurse(reply, &list); dbus_message_iter_get_arg_type(&list) == DBUS_TYPE_STRUCT;
         dbus_message_iter_next(&list)) {
        int fd = -1;
        dbus_message_iter_recurse(&list, &member);
        dbus_message_iter_next(&member);
        dbus_message_iter_get_basic(&member, &fd);
        if (fd >= 0 && close(fd) == 0)
            n++;
    }
    return n;
}

static void open_rom(DBusConnection *connection, const char *id, dbus_uint32_t max_fds)
{
    DBusError error = DBUS_ERROR_INIT;
    DBusMessageIter args;
    const char *status = "";
    DBusMessage *call = dbus_message_new_method_call("org.ruyaos.Platform1", "/org/ruyaos/Platform1",
                                                     "org.ruyaos.Platform1.Roms", "OpenRom");
    DBusMessage *reply;

    dbus_message_append_args(call, DBUS_TYPE_STRING, &id, DBUS_TYPE_UINT32, &max_fds, DBUS_TYPE_INVALID);
    reply = dbus_connection_send_with_reply_and_block(connection, call, 5000, &error);
    dbus_message_unref(call);
    if (!reply) {
        printf("OpenRom %u: %s\n", max_fds, error.name);
        dbus_error_free(&error);
        return;
    }
    dbus_message_iter_init(reply, &args);
    dbus_message_iter_get_basic(&args, &status);
    printf("OpenRom %u: %s, ", max_fds, status);
    dbus_message_iter_next(&args);
    printf("%d fds\n", count_fds(&args));
    dbus_message_unref(reply);
}

int main(int argc, char **argv)
{
    DBusError error = DBUS_ERROR_INIT;
    DBusConnection *connection;

    if (argc < 2) {
        fprintf(stderr, "usage: bus-libdbus <entry id> [cut]\n");
        return 2;
    }
    connection = dbus_bus_get(DBUS_BUS_SYSTEM, &error);
    if (!connection) {
        fprintf(stderr, "no bus: %s\n", error.message);
        return 1;
    }
    dbus_connection_set_exit_on_disconnect(connection, FALSE);
    if (argc > 2 && strcmp(argv[2], "cut") == 0) {
        open_rom(connection, argv[1], 128);
    } else {
        open_rom(connection, argv[1], 16);
        take_large_sets(connection);
        open_rom(connection, argv[1], 128);
    }
    printf("on the bus: %s\n", dbus_connection_get_is_connected(connection) ? "yes" : "no");
    return 0;
}
