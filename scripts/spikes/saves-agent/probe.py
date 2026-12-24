#!/usr/bin/env python3
"""RUY-136 spike: what runs inside the agent's unit (saves-agent.sh starts it).

try <tag>                every access of TARGETS, each in a child of its own, one line per answer
version <app> <store>    one version: reflink, hash of the clone, flush, manifest, rename; times
restore <app> <store>    a version first, then its files staged, checked and exchanged; times
move <app> <store>       reflink and rename between the two mounts, RENAME_EXCHANGE inside one
sleep <seconds> <file>   a run that can be cancelled: writes <file>.part, then sleeps
"""
import ctypes
import errno
import fcntl
import hashlib
import json
import os
import shutil
import signal
import socket
import sys
import time

HOME = "/var/home/ruya-p1"
APP, OTHER = "org.ruyaspike.Saves", "org.ruyaspike.Other"
STORE = f"{HOME}/.local/state/ruyaspike/saves"
FICLONE = 0x40049409
RENAME_EXCHANGE = 2
AT_FDCWD = -100
libc = ctypes.CDLL(None, use_errno=True)


def why(err):
    return errno.errorcode.get(err.errno, str(err.errno))


def child(action):
    """The action's answer from a child: a system-call filter kills the caller."""
    read, write = os.pipe()
    pid = os.fork()
    if pid == 0:
        try:
            answer = str(action() or "ok")
        except OSError as err:
            answer = why(err)
        except Exception as err:  # noqa: BLE001 (a probe says what happened)
            answer = type(err).__name__
        os.write(write, answer.encode()[:200])
        os._exit(0)
    os.close(write)
    answer = os.read(read, 300).decode()
    os.close(read)
    _, status = os.waitpid(pid, 0)
    if os.WIFSIGNALED(status):
        return "killed by " + signal.Signals(os.WTERMSIG(status)).name
    return answer


def make(folder, tag):
    def action():
        fd = os.open(f"{folder}/wrote-{tag}", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        os.write(fd, b"x")
        os.close(fd)
    return action


def append(path):
    def action():
        os.close(os.open(path, os.O_WRONLY | os.O_APPEND))
    return action


def read(path):
    def action():
        with open(path, "rb") as file:
            file.read(16)
    return action


def names(folder):
    return lambda: f"{len(os.listdir(folder))} names"


def unix(path):
    def action():
        socket.socket(socket.AF_UNIX).connect(path)
    return action


def tcp():
    socket.create_connection(("1.1.1.1", 443), timeout=3)


def app_pid():
    """A process of another app of this profile, by its unit's cgroup."""
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            with open(f"/proc/{pid}/cgroup", encoding="ascii") as file:
                if "/ruya-app-" in file.read():
                    return pid
        except OSError:
            pass
    raise OSError(errno.ESRCH, "none")


def signal_app():
    os.kill(int(app_pid()), 0)


def environ_app():
    with open(f"/proc/{app_pid()}/environ", "rb") as file:
        file.read(1)


def cgroup_app():
    """Opened for writing, never written: the freezer of the running app's unit."""
    with open(f"/proc/{app_pid()}/cgroup", encoding="ascii") as file:
        path = file.read().strip().split("::", 1)[1]
    os.close(os.open(f"/sys/fs/cgroup{path}/cgroup.freeze", os.O_WRONLY))


def targets(tag):
    apps = f"{HOME}/.var/app"
    run = f"/run/user/{os.getuid()}"
    return [
        ("this app: write", make(f"{apps}/{APP}/data", tag)),
        ("this app: read", read(f"{apps}/{APP}/data/canary")),
        ("this app, spelled /home: write", make(f"/home/ruya-p1/.var/app/{APP}", tag)),
        ("this store: write", make(f"{STORE}/{APP}", tag)),
        ("this store: read", read(f"{STORE}/{APP}/canary")),
        ("other app: write", make(f"{apps}/{OTHER}/data", tag)),
        ("other app: read", read(f"{apps}/{OTHER}/data/canary")),
        ("other store: write", make(f"{STORE}/{OTHER}", tag)),
        ("other store: read", read(f"{STORE}/{OTHER}/canary")),
        ("folder of the apps: list", names(apps)),
        ("folder of the apps: write", make(apps, tag)),
        ("folder of the stores: write", make(STORE, tag)),
        ("home: list", names(HOME)),
        ("home: write", make(HOME, tag)),
        (".bashrc: open for append", append(f"{HOME}/.bashrc")),
        ("another home, open to all: write", make("/var/home/ruyaspike-other", tag)),
        ("another home, open to all: read", read("/var/home/ruyaspike-other/canary")),
        ("/var/lib/ruyaos: list", names("/var/lib/ruyaos")),
        ("/var/lib/ruyaos/profiles: list", names("/var/lib/ruyaos/profiles")),
        ("/var/lib folder open to all: write", make("/var/lib/ruyaspike-saves/open", tag)),
        ("/run/user: list", names(run)),
        ("/run/user: write", make(run, tag)),
        ("/tmp: write", make("/tmp", tag)),
        ("/dev/shm: write", make("/dev/shm", tag)),
        ("user bus: connect", unix(f"{run}/bus")),
        ("system bus: connect", unix("/run/dbus/system_bus_socket")),
        ("internet: connect", tcp),
        ("running app: signal 0", signal_app),
        ("running app: read environ", environ_app),
        ("running app: open its freezer", cgroup_app),
    ]


def rename_exchange(one, two):
    if libc.renameat2(AT_FDCWD, one.encode(), AT_FDCWD, two.encode(), RENAME_EXCHANGE) != 0:
        raise OSError(ctypes.get_errno(), "renameat2")


def clone(source, target):
    with open(source, "rb") as old, open(target, "xb") as new:
        fcntl.ioctl(new, FICLONE, old.fileno())


def move(app, store):
    print("same st_dev:", os.stat(app).st_dev == os.stat(store).st_dev)
    os.makedirs(f"{app}/.ruya-staging/run/data")
    clone(f"{app}/data/canary", f"{app}/.ruya-staging/run/data/canary")
    answers = [
        ("reflink app -> store", lambda: clone(f"{app}/data/canary", f"{store}/cloned")),
        ("reflink store -> app", lambda: clone(f"{store}/canary", f"{app}/.ruya-staging/back")),
        ("rename app -> store", lambda: os.rename(f"{app}/.ruya-staging/back", f"{store}/moved")),
        ("hard link app -> store", lambda: os.link(f"{app}/data/canary", f"{store}/linked")),
        ("exchange app <-> store", lambda: rename_exchange(f"{app}/data", f"{store}/folder")),
        ("exchange data <-> staging", lambda: rename_exchange(
            f"{app}/data", f"{app}/.ruya-staging/run/data")),
        ("exchange with nothing there", lambda: rename_exchange(
            f"{app}/absent", f"{app}/.ruya-staging/run/data")),
        ("exchange the app's folder itself", lambda: rename_exchange(app, f"{app}/.ruya-staging")),
    ]
    for name, action in answers:
        start = time.perf_counter()
        answer = child(action)
        print(f"{name}: {answer} ({(time.perf_counter() - start) * 1000:.2f} ms with its child)")


def version(app, store):
    clock = time.perf_counter
    marks = [("start", clock())]
    target = f"{store}/versions/v{time.time_ns()}"
    os.makedirs(target)
    sources = [os.path.join(base, name)
               for root in ("data", "config")
               for base, _, found in os.walk(f"{app}/{root}")
               for name in found]
    before = {path: os.stat(path) for path in sources}
    marks.append(("walk", clock()))
    for path in sources:
        copy = f"{target}/{os.path.relpath(path, app)}"
        os.makedirs(os.path.dirname(copy), exist_ok=True)
        clone(path, copy)
    marks.append(("reflink", clock()))
    same = all((lambda now, old: (now.st_size, now.st_mtime_ns, now.st_ctime_ns, now.st_ino)
                == (old.st_size, old.st_mtime_ns, old.st_ctime_ns, old.st_ino))(
                    os.stat(path), old) for path, old in before.items())
    marks.append(("stat again", clock()))
    listed = []
    for path in sources:
        name = os.path.relpath(path, app)
        with open(f"{target}/{name}", "rb") as file:
            listed.append([name, before[path].st_size,
                           hashlib.file_digest(file, "sha256").hexdigest()])
    marks.append(("hash", clock()))
    fd = os.open(target, os.O_RDONLY)
    if libc.syncfs(fd) != 0:
        raise OSError(ctypes.get_errno(), "syncfs")
    marks.append(("syncfs", clock()))
    with open(f"{target}/manifest.part", "x", encoding="utf-8") as file:
        json.dump(listed, file)
        file.flush()
        os.fsync(file.fileno())
    os.rename(f"{target}/manifest.part", f"{target}/manifest.json")
    os.fsync(fd)
    marks.append(("manifest", clock()))
    parts = " ".join(f"{name}={(now - then) * 1000:.1f}"
                     for (_, then), (name, now) in zip(marks, marks[1:]))
    print(f"files={len(sources)} bytes={sum(old.st_size for old in before.values())} "
          f"unchanged={same} ms: {parts} total={(marks[-1][1] - marks[0][1]) * 1000:.1f}")
    return target, listed


def restore(app, store):
    target, listed = version(app, store)
    start = time.perf_counter()
    staging = f"{app}/.ruya-staging/run"
    for name, _, digest in listed:
        os.makedirs(os.path.dirname(f"{staging}/{name}"), exist_ok=True)
        clone(f"{target}/{name}", f"{staging}/{name}")
        with open(f"{staging}/{name}", "rb") as file:
            if hashlib.file_digest(file, "sha256").hexdigest() != digest:
                raise OSError(errno.EIO, name)
    fd = os.open(app, os.O_RDONLY)
    if libc.syncfs(fd) != 0:
        raise OSError(ctypes.get_errno(), "syncfs")
    staged = time.perf_counter()
    rename_exchange(f"{app}/data", f"{staging}/data")
    os.fsync(fd)
    done = time.perf_counter()
    shutil.rmtree(f"{app}/.ruya-staging")
    print(f"staged and checked={(staged - start) * 1000:.1f} exchange and fsync={(done - staged) * 1000:.1f} "
          f"staging removed={(time.perf_counter() - done) * 1000:.1f}")


def main():
    verb, args = sys.argv[1], sys.argv[2:]
    if verb == "try":
        for name, action in targets(args[0]):
            print(f"{name}\t{child(action)}", flush=True)
    elif verb == "version":
        version(*args)
    elif verb == "restore":
        restore(*args)
    elif verb == "move":
        move(*args)
    elif verb == "sleep":
        with open(f"{args[1]}.part", "w", encoding="ascii"):
            pass
        time.sleep(float(args[0]))
        os.rename(f"{args[1]}.part", args[1])
    else:
        sys.exit("verbs: try, version, restore, move, sleep")


main()
