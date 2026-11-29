#!/usr/bin/env python3
"""Host test of scripts/vm-platform-probe.py's `helper` command (RUY-1342): the identity helper refuses a peer
that is not ruya-platform without reading its request, and closes, so the probe's send, 2 s after it connected,
gets EPIPE while the refusal is already queued (SOCK_SEQPACKET keeps it). helper() must still read that
refusal. The sockets, the pidfd and the sleep are fakes, so this runs on a host without AF_UNIX
SOCK_SEQPACKET. Run by scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..." lines like that
script; exit 1 on a failure."""
import importlib.util
import os
import struct
import sys
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("vm_platform_probe", os.path.join(here, "vm-platform-probe.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

fails = 0


def check(name, cond, detail=""):
    global fails
    if cond:
        print("    ok   " + name)
    else:
        fails += 1
        print("    FAIL %s %s" % (name, detail))


def run_helper(connect_error=None, send_error=None, reply=b""):
    """probe.helper("/sock", 65534) with a fake socket; returns (its answer, the order of the calls)."""
    calls = []

    class FakeSocket:
        def __init__(self, family, kind):
            pass

        def connect(self, path):
            calls.append("connect")
            if connect_error:
                raise connect_error

        def recv(self, size):
            calls.append("recv")
            return reply

    def send_fds(sock, buffers, fds):
        calls.append("send")
        if send_error:
            raise send_error

    probe.socket = types.SimpleNamespace(AF_UNIX=1, SOCK_SEQPACKET=5, socket=FakeSocket, send_fds=send_fds)
    probe.os = types.SimpleNamespace(getpid=lambda: 4242, pidfd_open=lambda pid: 99)
    probe.time = types.SimpleNamespace(sleep=lambda t: calls.append("sleep"))
    return probe.helper("/sock", 65534), calls


NOT_THE_DOOR = bytes([1, 2])  # version 1, refusal code 2: the wire's REFUSALS[2]
FILES = bytes([1, 0]) + struct.pack("<I", 4242) + bytes([1])  # version 1, files, pid 4242, info code 1 (missing)

got, calls = run_helper(reply=FILES)
check("an answered request prints the files answer", got == "helper files pid 4242 info missing", got)
check("it connects, waits, sends, then reads", calls == ["connect", "sleep", "send", "recv"], calls)

for err in (BrokenPipeError(32, "Broken pipe"), ConnectionResetError(104, "Connection reset by peer")):
    got, calls = run_helper(send_error=err, reply=NOT_THE_DOOR)
    check("%s on the send: the queued refusal is still read" % type(err).__name__, got == "helper refused not-the-door", got)
    check("%s on the send: it reads after the failed send" % type(err).__name__, calls == ["connect", "sleep", "send", "recv"], calls)

got, calls = run_helper(send_error=BrokenPipeError(32, "Broken pipe"), reply=b"")
check("a closed helper with nothing queued is malformed, not a crash", got == "helper malformed b''", got)

got, calls = run_helper(send_error=PermissionError(13, "Permission denied"), reply=NOT_THE_DOOR)
check("another send error is still an error (not read as an answer)", got == "helper error PermissionError", got)
check("another send error: nothing is read", "recv" not in calls, calls)

got, calls = run_helper(connect_error=PermissionError(13, "Permission denied"), reply=NOT_THE_DOOR)
check("a refused connect (a profile user) is still 'helper error PermissionError'", got == "helper error PermissionError", got)
check("a refused connect: nothing is sent", calls == ["connect"], calls)

sys.exit(1 if fails else 0)
