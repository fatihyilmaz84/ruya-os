#!/usr/bin/env python3
"""The app runtime org.ruyaos.BasePlatform (ADR-015 A5, RUY-2549): made of the files of the image's own packages.

Run by the stage base-runtime of image/Containerfile, with the stage os-packages mounted read-only, and once more by
the final stage. Each check is a command of its own on a file tree, so scripts/test-vm-checks.sh runs them without an
image build. Every problem names the file and the package.

  collect <image root> <image table> <lists> <out>
      Copies what <lists>/roots names, and every library those files link to, out of the image into <out>/tree
      (and the files the repository carries out of <lists>/files)
      (usr/ and etc/). Writes <out>/contents (one line per path: path, kind, package, source), <out>/runtime-packages
      (the image's /usr/share/ruyaos/flatpak/runtime-packages) and <out>/timestamp (the newest build time of its
      packages). Fails on a root that matches nothing, a dangling link, a file no package owns, a package outside
      <lists>/packages and a listed one that gives nothing.
  table <root>           the package table of a root (its RPM database), on stdout
  links <out>            every library and program resolves inside the tree alone: libraries and symbols (`ldd -r`)
  nvidia <out> <image root> <image table>
      The image's own NVIDIA EGL and Wayland libraries resolve inside the runtime, where Flatpak mounts a driver. They
      are put there for the check and taken out again: nothing of them ships, and it needs no NVIDIA hardware.
  bytes <contents> <files> <image root> <lists>
      Every file of the runtime is the image's own, or the repository's (<lists>/files): SHA-256, link target, may it be
      run. <files> is <out>/tree or a deployed runtime's files/.
  versions <runtime-packages> <image table>    every package of the runtime is in the image, in the same version
  metadata <metadata> <os-release>
      It holds the runtime's name, ref and SDK, and the shared GL point with the settings of ADR-015 A5.5, and nothing
      else: an app inherits its runtime's permissions and environment. The branch is the image's Fedora release.
  size <tree> <budget>   the compressed size, against the budget
  qml <tree> <qmlimportscanner> <source folder>...
      Every module the QML files import is in the runtime with its plugin, or is built by one of the folders (`URI` in a
      CMake list).
  export <out> <metadata> <repo>    the runtime as the only commit of the new repository <repo>

A package table has two kinds of tab-separated lines: `P name version licence source-package build-time` and
`F name path`.
"""
import glob
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import time

LOADER = "/usr/lib64/ld-linux-x86-64.so.2"
# The files the repository carries (<lists>/files; its README has their origin), under a package name of their own.
CARRIED = "ruyaos-runtime-files"
# The one extension point, and what it says: Flathub's NVIDIA driver is mounted there (ADR-015 A5.5).
POINT = "org.freedesktop.Platform.GL"
POINT_KEYS = {
    "version": "1.4", "directory": "lib64/GL", "subdirectories": "true", "add-ld-path": "lib",
    "merge-dirs": "egl/egl_external_platform.d;glvnd/egl_vendor.d;lib/gbm", "enable-if": "active-gl-driver",
    "no-autodownload": "true", "autodelete": "false"}
# The image's packages that hold NVIDIA's EGL, and its libraries that draw into a Wayland window (the allocator is its
# back end of libgbm).
NVIDIA_PACKAGES = ("xorg-x11-drv-nvidia-libs", "egl-wayland", "egl-wayland2", "egl-gbm")
NVIDIA_LIBRARIES = ("libEGL_nvidia.so.*", "libnvidia-eglcore.so.*", "libnvidia-glsi.so.*", "libnvidia-egl-wayland.so.*",
                    "libnvidia-egl-wayland2.so.*", "libnvidia-egl-gbm.so.*", "libnvidia-allocator.so.*")
# What no package holds: where the driver is mounted, and the links into it. They point at nothing until it is there. The
# last is its back end of libgbm, which looks only in this folder, where Mesa's own is too.
MADE = {"/usr/lib64/GL": None, "/etc/egl": "../lib64/GL/egl", "/etc/glvnd": "../lib64/GL/glvnd",
        "/usr/lib64/gbm/nvidia-drm_gbm.so": "../GL/lib/gbm/nvidia-drm_gbm.so"}
# What Flatpak puts into every runtime it installs: empty files, over which it mounts the sandbox's own, and one link.
FLATPAK_MAKES = {"/.ref": "", "/etc/passwd": "", "/etc/group": "", "/etc/machine-id": "",
                 "/etc/resolv.conf": "/run/host/monitor/resolv.conf"}


def fail(problems):
    if problems:
        sys.exit("\n".join("build-runtime: " + p for p in dict.fromkeys(problems)))


def say(text):
    print("build-runtime: " + text, flush=True)


def lines(path):
    """The lines of a list that are neither blank nor a comment, as (first word, the rest)."""
    out = []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if line.strip() and not line.startswith("#"):
                word, _, reason = line.strip().partition(" ")
                if not reason.strip():
                    fail(["%s:%d: %s has no reason" % (path, n, word)])
                out.append((word, reason.strip()))
    return out


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


# --- packages -----------------------------------------------------------------------------------------------------

QUERY = ("P\t%{NAME}\t%{EVR}\t%{LICENSE}\t%{SOURCERPM}\t%{BUILDTIME}\n"
         "[F\t%{=NAME}\t%{FILENAMES}\n]")


def rpm_table(root):
    done = subprocess.run(["rpm", "--dbpath", os.path.abspath(root).rstrip("/") + "/usr/lib/sysimage/rpm", "-qa", "--qf", QUERY],
                          stdout=subprocess.PIPE, text=True, check=True)
    if not done.stdout:
        fail(["%s: no package" % root])
    sys.stdout.write(done.stdout)


class Source:
    """A root whose files belong to packages: the image, or the repository's folder of carried files."""

    def __init__(self, name, root, table):
        self.name, self.root = name, os.path.abspath(root)
        self.packages, self.owners, self.folders = {}, {}, {}
        # Sorted: a path of two packages always has the same owner.
        for line in sorted(table.splitlines()):
            kind, name, *rest = line.split("\t")
            if kind == "P":
                self.packages[name] = rest
            elif rest[0].startswith(("/usr/", "/etc/", "/lib", "/bin/", "/sbin/")):
                folder, base = os.path.split(rest[0])
                self.owners.setdefault(self.folder(folder) + "/" + base, name)

    def folder(self, path):
        """The folder without links on its way (/lib64 is /usr/lib64); a folder that is not there stays as it is."""
        if path not in self.folders:
            self.folders[path] = (self.resolve(path) or [path])[-1]
        return self.folders[path]

    def resolve(self, path):
        """The links under /usr and /etc on the way to `path`, then the path it ends at; None when it dangles."""
        found, todo, here, steps = [], [p for p in path.split("/") if p], "", 0
        while todo:
            part = todo.pop(0)
            if part in (".", ".."):
                here = os.path.dirname(here).rstrip("/") if part == ".." else here
                continue
            real = self.root + here + "/" + part
            if os.path.islink(real):
                steps += 1
                if steps > 40:
                    return None
                if here:
                    found.append(here + "/" + part)
                target = os.readlink(real)
                here = "" if target.startswith("/") else here
                todo = [p for p in target.split("/") if p] + todo
            elif os.path.lexists(real):
                here += "/" + part
            else:
                return None
        return found + [here or "/"]


def carried(lists):
    """The files the repository carries, as a package of its own. Its build time is 0: the commit's time is a package's."""
    root = os.path.abspath(lists + "/files")
    paths = [folder[len(root):] + "/" + name for folder, _, names in os.walk(root) if folder != root for name in names]
    return Source("repository", root, "\n".join(["P\t%s\t-\tMIT\tthis repository\t0" % CARRIED]
                                               + ["F\t%s\t%s" % (CARRIED, p) for p in paths]))


def executable(source, path):
    """May the file be run? One of the repository never: a checkout on Windows cannot tell."""
    return source.name == "image" and bool(os.stat(source.root + path).st_mode & stat.S_IXUSR)


# --- collect ------------------------------------------------------------------------------------------------------

def is_elf(path):
    with open(path, "rb") as f:
        return f.read(4) == b"\x7fELF"


def loader(root, path, *options):
    """What the root's own loader says about one library or program: (paths it loads, what is missing)."""
    def enter():
        os.chroot(root)
        os.chdir("/")
    # Without the cache: the image's points at the drivers of RPM Fusion first, and in the sandbox Flatpak makes its own.
    # And without glibc-hwcaps (no folder has the name `none`): there the loader takes what suits this machine's processor.
    done = subprocess.run([LOADER, "--inhibit-cache", "--glibc-hwcaps-mask", "none", *options, path], preexec_fn=enter, text=True,
                          env={"LD_TRACE_LOADED_OBJECTS": "1", "LD_WARN": "yes", "LD_BIND_NOW": "yes"},
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    loads = re.findall(r"^\t(?:\S+ => )?(/\S+) \(0x", done.stdout, re.M)
    missing = [s.strip() for s in (done.stdout + done.stderr).splitlines()
               if re.search(r"not found|undefined symbol|error while loading|symbol lookup error", s)]
    # A library that is not there takes its symbols along: name the library.
    missing = [s for s in missing if "not found" in s] or missing
    if done.returncode and not missing:
        missing = ["the loader ended with %d: %s" % (done.returncode, done.stderr.strip())]
    return loads, missing


def collect(image_root, image_table, lists, out):
    image, repository = Source("image", image_root, read(image_table)), carried(lists)
    problems, contents, todo = [], {}, []

    def add(source, path):
        way = source.resolve(path)
        if way is None:
            problems.append("%s (%s): a link to nothing, or not there" % (path, source.owners.get(path, "no package")))
            return
        for p in way:
            if p in contents or not p.startswith(("/usr/", "/etc/")):
                continue
            real = source.root + p
            if os.path.isdir(real) and not os.path.islink(real):
                continue
            owner = source.owners.get(p)
            if owner is None:
                problems.append("%s: no package of %s owns it" % (p, source.name))
            contents[p] = ("link" if os.path.islink(real) else "file", owner, source)
            if contents[p][0] == "file" and source is image and is_elf(real):
                todo.append(p)

    for root, _ in lines(lists + "/roots"):
        source, path = image, root
        if root.startswith("files:"):
            source, path = repository, root.partition(":")[2]
        before = len(contents)
        if path.endswith("/"):
            add(source, path.rstrip("/"))
            start = source.folder(path.rstrip("/"))
            for folder, dirs, files in os.walk(source.root + start):
                dirs.sort()
                for name in sorted(files + [d for d in dirs if os.path.islink(folder + "/" + d)]):
                    add(source, folder[len(source.root):] + "/" + name)
            hits = len(contents) - before
        else:
            found = [p[len(source.root):] for p in sorted(glob.glob(source.root + path))
                     if os.path.islink(p) or not os.path.isdir(p)]
            for p in found:
                add(source, p)
            hits = len(found)
        if not hits:
            problems.append("roots: %s gives no file" % root)
    while todo:
        path = todo.pop()
        if path == LOADER:
            continue
        loads, missing = loader(image.root, path)
        problems += ["%s (%s), in the image: %s" % (path, contents[path][1], m) for m in missing]
        for p in loads:
            add(image, p)
    fail(problems)

    gives = {}
    for path, (_, owner, source) in sorted(contents.items()):
        gives.setdefault((owner, source.name), []).append(path)
    listed = [name for name, _ in lines(lists + "/packages")]
    problems += ["packages: %s is listed twice" % n for n in sorted({n for n in listed if listed.count(n) > 1})]
    for (owner, _), paths in sorted(gives.items()):
        if owner not in listed + [CARRIED]:
            problems.append("package %s is not in packages and gives %s%s" % (
                owner, ", ".join(paths[:3]), " and %d more" % (len(paths) - 3) if len(paths) > 3 else ""))
    given = {owner for owner, _ in gives}
    problems += ["package %s is in packages and gives nothing" % n for n in listed if n not in given]
    fail(problems)

    tree = out + "/tree"
    os.makedirs(tree)
    rows = []
    for path, (kind, owner, source) in contents.items():
        real, copy = source.root + path, tree + path
        os.makedirs(os.path.dirname(copy), exist_ok=True)
        if kind == "link":
            os.symlink(os.readlink(real), copy)
        else:
            shutil.copyfile(real, copy)
            os.chmod(copy, 0o755 if executable(source, path) else 0o644)
        rows.append((path, kind, owner, source.name))
    for path, target in MADE.items():
        if path in contents:
            fail(["%s (%s): the runtime makes this path itself" % (path, contents[path][1])])
        os.makedirs(tree + os.path.dirname(path), exist_ok=True)
        if target is None:
            os.mkdir(tree + path)
        else:
            os.symlink(target, tree + path)
        rows.append((path, "folder" if target is None else "link", "-", "made"))
    write(out + "/contents", "".join("\t".join(r) + "\n" for r in sorted(rows)))

    text = ["# The packages the app runtime org.ruyaos.BasePlatform is made of (ADR-015 A5): name, version, licence,",
            "# source package, and where its files are from: `image` (the console's own package) or `repository` (carried)."]
    newest = 0
    for owner, source in sorted(gives):
        evr, licence, srpm, built = (image if source == "image" else repository).packages[owner]
        text.append("\t".join((owner, evr, licence, srpm, source)))
        newest = max(newest, int(built))
    write(out + "/runtime-packages", "\n".join(text) + "\n")
    write(out + "/timestamp", time.strftime("%Y-%m-%dT%H:%M:%SZ\n", time.gmtime(newest)))
    say("%d paths of %d packages" % (len(rows), len(given - {CARRIED})))


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def read_contents(path):
    return {p: rest for p, *rest in (line.split("\t") for line in read(path).splitlines())}


# --- checks -------------------------------------------------------------------------------------------------------

def links(out):
    tree, contents, problems, n = os.path.abspath(out + "/tree"), read_contents(out + "/contents"), [], 0
    for path, (kind, owner, source) in contents.items():
        if kind != "file" or path == LOADER or not is_elf(tree + path):
            continue
        n += 1
        problems += ["%s (%s), in the runtime: %s" % (path, owner, m) for m in loader(tree, path)[1]]
    if not n:
        problems.append("%s: no library or program" % tree)
    fail(problems)
    say("%d libraries and programs resolve inside the runtime" % n)


def nvidia(out, image_root, image_table):
    tree, image, problems = os.path.abspath(out + "/tree"), Source("image", image_root, read(image_table)), []
    place, mounted = "/usr/lib64/GL/nvidia/lib", tree + "/usr/lib64/GL/nvidia"

    def put(name):
        shutil.copyfile(image.root + "/usr/lib64/" + name, tree + place + "/" + name)

    os.makedirs(tree + place)
    try:
        todo, done = [], set()
        for pattern in NVIDIA_LIBRARIES:
            found = [p for p in sorted(glob.glob(image.root + "/usr/lib64/" + pattern)) if not os.path.islink(p)]
            if not found:
                problems.append("the image has no /usr/lib64/%s" % pattern)
            todo += [os.path.basename(p) for p in found]
        for name in todo:
            put(name)
        while todo:
            name = todo.pop()
            if name in done:
                continue
            owner = image.owners.get("/usr/lib64/" + name, "no package")
            missing = [(m, m.split(" ")[0]) for m in loader(tree, place + "/" + name, "--library-path", place)[1]]
            givers = {needs: image.owners.get("/usr/lib64/" + needs, "no package") for _, needs in missing}
            own = sorted(needs for needs, giver in givers.items() if giver in NVIDIA_PACKAGES)
            if own:
                # The driver brings these itself: add them, then look at this one again.
                for needs in own:
                    put(needs)
                todo += [name] + own
                continue
            done.add(name)
            problems += ["NVIDIA's %s (%s), in the runtime: %s%s" % (
                name, owner, m, " (of %s)" % givers[needs] if m.endswith("=> not found") else "") for m, needs in missing]
    finally:
        shutil.rmtree(mounted)
    fail(problems)
    say("%d of NVIDIA's libraries resolve inside the runtime" % len(done))


def bytes_equal(contents_file, files, image_root, lists):
    contents, problems, n = read_contents(contents_file), [], 0
    sources = {"image": Source("image", image_root, ""), "repository": carried(lists)}
    # A deployed runtime is what /usr is in the sandbox, with etc/ in it; the tree has usr/ and etc/ side by side.
    deployed = not os.path.isdir(files + "/usr")

    def place(path):
        return files + (path[len("/usr"):] if deployed and path.startswith("/usr/") else path)

    known = {place(p) for p in contents}
    for folder, dirs, names in os.walk(files):
        for name in names + [d for d in dirs if os.path.islink(folder + "/" + d)]:
            path = folder + "/" + name
            has = os.readlink(path) if os.path.islink(path) else "" if not os.path.getsize(path) else None
            if path not in known and not (deployed and has == FLATPAK_MAKES.get(path[len(files):], "none")):
                problems.append("%s: not in the runtime's contents" % path)
    for path, (kind, owner, source) in contents.items():
        here = place(path)
        if not os.path.lexists(here):
            problems.append("%s (%s): missing in the runtime" % (path, owner))
            continue
        if source == "made":
            is_now = "a link to " + os.readlink(here) if os.path.islink(here) else "a folder" if os.path.isdir(here) else "a file"
            made = "a folder" if kind == "folder" else "a link to " + MADE[path]
            if is_now != made:
                problems.append("%s: %s, not %s" % (path, is_now, made))
            continue
        there = sources[source].root.rstrip("/") + path
        n += 1
        if not os.path.lexists(there):
            problems.append("%s (%s): the %s has no such file" % (path, owner, source))
        elif os.path.islink(here) != os.path.islink(there) or (kind == "link") != os.path.islink(here):
            problems.append("%s (%s): a link on one side only" % (path, owner))
        elif kind == "link":
            if os.readlink(here) != os.readlink(there):
                problems.append("%s (%s): links to %s, in the %s to %s" % (
                    path, owner, os.readlink(here), source, os.readlink(there)))
        elif sha256(here) != sha256(there):
            problems.append("%s (%s): not the bytes of the %s" % (path, owner, source))
        elif bool(os.stat(here).st_mode & stat.S_IXUSR) != executable(sources[source], path):
            problems.append("%s (%s): %s, in the %s it is not so" % (
                path, owner, "may be run" if os.stat(here).st_mode & stat.S_IXUSR else "may not be run", source))
    fail(problems)
    say("%d files and links are the image's or the repository's own" % n)


def versions(listing, image_table):
    have = {p[1]: p[2] for p in (line.split("\t") for line in read(image_table).splitlines()) if p[0] == "P"}
    problems, n = [], 0
    for line in read(listing).splitlines():
        if line.startswith("#"):
            continue
        name, evr, _, _, source = line.split("\t")
        if source == "image":
            n += 1
            if have.get(name) != evr:
                problems.append("package %s: %s in the runtime, %s in the image" % (name, evr, have.get(name, "not")))
    if not n:
        problems.append("%s names no package of the image" % listing)
    fail(problems)
    say("%d packages have the image's versions" % n)


def runtime_ref(metadata):
    text = read(metadata)
    ref = re.search(r"^runtime=(.*)$", text, re.M)
    return text, ref.group(1) if ref else ""


def metadata_check(metadata, os_release):
    text, ref = runtime_ref(metadata)
    release = re.search(r'^VERSION_ID="?(\d+)', read(os_release), re.M).group(1)
    problems, groups, want = [], {}, "org.ruyaos.BasePlatform/x86_64/f" + release
    if ref != want:
        problems.append("%s: runtime=%s, not %s (the branch is the image's Fedora release)" % (metadata, ref, want))
    allowed = {"[Runtime]": {"name": "org.ruyaos.BasePlatform", "runtime": want, "sdk": "org.ruyaos.BaseSdk/x86_64/f" + release},
               "[Extension %s]" % POINT: POINT_KEYS}
    group = None
    for n, line in enumerate(text.split("\n"), 1):
        key, equals, value = line.partition("=")
        if line in allowed and line not in groups:
            group = groups[line] = {}
        elif line and not (equals and group is not None and key not in group):
            problems.append("%s:%d: `%s`: only the groups %s, each once with its keys once" % (
                metadata, n, line, " and ".join(allowed)))
        elif line:
            group[key] = value
    for name, keys in allowed.items():
        has = groups.get(name, {})
        problems += ["%s: %s has %s=%s, not %s (ADR-015 A5.5)" % (metadata, name, k, has.get(k), keys.get(k))
                     for k in sorted(set(keys) | set(has)) if has.get(k) != keys.get(k) and not (k == "runtime" and ref != want)]
    fail(problems)
    say("%s declares only %s" % (ref, POINT))


class Counter(io.RawIOBase):
    count = 0

    def writable(self):
        return True

    def write(self, data):
        self.count += len(data)
        return len(data)


def size(tree, budget):
    (allowed, _), = lines(budget)
    counter, installed = Counter(), 0
    with gzip.GzipFile(fileobj=counter, mode="wb", compresslevel=6, mtime=0) as z:
        with tarfile.open(fileobj=z, mode="w|") as tar:
            for folder, dirs, names in os.walk(tree):
                dirs.sort()
                for name in sorted(names):
                    installed += os.lstat(folder + "/" + name).st_size
                    tar.add(folder + "/" + name, recursive=False)
    mib = counter.count / 1048576
    say("%.1f MiB compressed, %.1f MiB installed, budget %s MiB" % (mib, installed / 1048576, allowed))
    if mib > float(allowed):
        biggest = sorted(((os.lstat(os.path.join(d, n)).st_size, os.path.join(d, n)[len(tree):])
                          for d, _, names in os.walk(tree) for n in names), reverse=True)[:5]
        fail(["the runtime is %.1f MiB compressed, the budget is %s; its biggest files: %s" % (
            mib, allowed, ", ".join("%s (%.0f MiB)" % (n, s / 1048576) for s, n in biggest))])


def qml(tree, scanner, *folders):
    files, own = [], set()
    for top in folders:
        for folder, dirs, names in os.walk(top):
            dirs[:] = sorted(d for d in dirs if d not in ("tests", "testsupport") and not d.startswith("build"))
            files += [folder + "/" + n for n in sorted(names) if n.endswith(".qml")]
            for name in names:
                if name.endswith(".txt"):
                    own |= set(re.findall(r"^\s*URI\s+([\w.]+)", read(folder + "/" + name), re.M))
    if not files:
        fail(["qml: no QML file in %s" % " ".join(folders)])
    path = tree + "/usr/lib64/qt6/qml"
    done = subprocess.run([scanner, "-qmlFiles", *files, "-importPath", path], stdout=subprocess.PIPE, text=True, check=True)
    modules = [m for m in json.loads(done.stdout) if m["type"] == "module"]
    problems = ["the QML module %s is not in the runtime (imported from %s; add it to roots)" % (
        m["name"], ", ".join(importers(files, m["name"])) or "a module of the runtime")
        for m in modules if m["name"] not in own and not m.get("path", "").startswith(path + "/")]
    # A module without its plugin is there for the scanner, and fails when an app imports it.
    problems += ["the QML module %s: its plugin lib%s.so is not in the runtime (%s)" % (m["name"], plugin, m["path"][len(tree):])
                 for m in modules if m["name"] not in own and m.get("path", "").startswith(path + "/")
                 for plugin in m.get("plugin", "").split() if not os.path.exists("%s/lib%s.so" % (m["path"], plugin))]
    if not any(m["name"] not in own for m in modules):
        problems.append("qml: %s names no module of Qt" % scanner)
    fail(problems)
    say("%d QML files import %d modules, all there" % (len(files), len(modules)))


def importers(files, module):
    pattern = re.compile(r"^\s*import\s+%s\b(?!\.)" % re.escape(module), re.M)
    return [path for path in files if pattern.search(read(path))][:3]


# --- export -------------------------------------------------------------------------------------------------------

def export(out, metadata, repo):
    _, ref = runtime_ref(metadata)
    build = out + "/build"
    shutil.rmtree(build, ignore_errors=True)
    shutil.copytree(out + "/tree/usr", build + "/files", symlinks=True)
    shutil.copytree(out + "/tree/etc", build + "/files/etc", symlinks=True)
    shutil.copyfile(metadata, build + "/metadata")
    stamp = read(out + "/timestamp").strip()
    subprocess.run(["flatpak", "build-export", "--disable-sandbox", "--runtime", "--files=files", "--timestamp=" + stamp,
                    repo, build, ref.split("/")[2]], check=True)
    shutil.rmtree(build)
    commit = subprocess.run(["ostree", "rev-parse", "--repo=" + repo, "runtime/" + ref], check=True, text=True,
                            stdout=subprocess.PIPE).stdout.strip()
    say("runtime/%s is commit %s of %s" % (ref, commit, stamp))


COMMANDS = {
    "collect": (collect, 4, 4), "links": (links, 1, 1), "nvidia": (nvidia, 3, 3),
    "bytes": (bytes_equal, 4, 4), "versions": (versions, 2, 2),
    "metadata": (metadata_check, 2, 2), "size": (size, 2, 2), "qml": (qml, 3, 99), "export": (export, 3, 3),
    "table": (rpm_table, 1, 1),
}

if __name__ == "__main__":
    name, args = (sys.argv + [""])[1], sys.argv[2:]
    if name not in COMMANDS or not COMMANDS[name][1] <= len(args) <= COMMANDS[name][2]:
        sys.exit("usage: build-runtime.py %s (see the top of the file)" % "|".join(COMMANDS))
    COMMANDS[name][0](*args)
