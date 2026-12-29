#!/usr/bin/env python3
"""The test games of vm-session-check.sh stop-save (RUY-2491), run inside a Flatpak test app's sandbox with a copy of the
guest's python3. A game that saves only when it is asked to quit, and that dies like most when it loses its connection:

  vm-stop-save-client.py bus       holds a session bus connection of libdbus, with its default: libdbus itself ends the
                                   process (_exit(1)) when the bus connection closes (dbus_bus_get's exit_on_disconnect)
  vm-stop-save-client.py x11       holds an X11 connection and exits 1 when the server closes it, as Xlib does
  vm-stop-save-client.py stubborn  as `bus`, but ignores SIGTERM: it runs until SIGKILL, or until its bus goes

It writes "up" to $XDG_DATA_HOME/started once it is connected. SAVE_SECS after a SIGTERM, still connected, it writes "saved"
to $XDG_DATA_HOME/saved and exits 0."""
import ctypes
import importlib.util
import os
import signal
import socket
import sys
import time

SAVE_SECS = 1.5
STEP_MS = 50


def bus_pump():
    dbus = ctypes.CDLL("libdbus-1.so.3")
    dbus.dbus_bus_get.restype = ctypes.c_void_p
    dbus.dbus_connection_read_write_dispatch.argtypes = [ctypes.c_void_p, ctypes.c_int]
    conn = dbus.dbus_bus_get(0, None)   # DBUS_BUS_SESSION
    if not conn:
        sys.exit("no session bus")
    return lambda: dbus.dbus_connection_read_write_dispatch(conn, STEP_MS)


def x11_pump(display=None, xauthority=None):
    here = os.path.dirname(os.path.abspath(__file__))
    spec = importlib.util.spec_from_file_location("vm_x11_client", os.path.join(here, "vm-x11-client.py"))
    x11 = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(x11)
    number = (display or os.environ["DISPLAY"]).split(":")[1].split(".")[0]
    cookie = x11.cookie_of(xauthority or os.environ["XAUTHORITY"], number)
    sock = x11.connect("/tmp/.X11-unix/X" + number)
    sock.sendall(x11.setup_request(x11.COOKIE_NAME, cookie))
    return socket_pump(sock)


def socket_pump(sock):
    """Reads what the server sends; its closing ends the program."""
    sock.settimeout(STEP_MS / 1000)

    def pump():
        try:
            if not sock.recv(4096):
                sys.exit(1)
        except socket.timeout:
            pass
        except OSError:
            sys.exit(1)
    return pump


def write(name, text):
    with open(os.path.join(os.environ["XDG_DATA_HOME"], name), "w", encoding="utf-8") as f:
        f.write(text + "\n")


def play(pump, stubborn=False):
    asked = []
    signal.signal(signal.SIGTERM, signal.SIG_IGN if stubborn else lambda *_: asked.append(time.monotonic()))
    write("started", "up")
    while not asked or time.monotonic() - asked[0] < SAVE_SECS:
        pump()
    write("saved", "saved")


def main():
    mode = sys.argv[1] if len(sys.argv) == 2 else ""
    if mode not in ("bus", "x11", "stubborn"):
        sys.exit(__doc__)
    play(x11_pump() if mode == "x11" else bus_pump(), mode == "stubborn")


if __name__ == "__main__":
    main()
