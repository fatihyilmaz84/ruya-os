#!/usr/bin/env bash
# The test runtime of the VM checks' Flatpak fixtures (RUY-1515), sourced by vm-platform-check.sh,
# vm-session-check.sh, vm-x11-check.sh and scripts/spikes/rom-fd/spike-check.sh: one place that builds it.
# A fixture carries what it runs. It never reaches the image's /usr through the host-os filesystem token, because the
# image's global override denies that token (ADR-048 A15 (i) point 5) and lint-vm-checks.ps1 refuses it.
#
# The caller sets $rt (the runtime id) and, for rt_export, nothing else: the repository is $RT_WORK/repo.
#   rt_init <work>        a fresh <work> with the runtime's /usr: bash as sh, and the libraries it loads
#   rt_add_program <path>...   each program into /usr/bin, and its ldd closure
#   rt_add_tree <dir>...  each directory (under /usr) at the same path in the runtime, and the ldd closure of
#                         every *.so* in it (Qt plugins, Python's lib-dynload)
#   rt_add_python         /usr/bin/python3, its standard library and what its extension modules load
#   rt_export             writes the runtime's metadata and exports it into $RT_WORK/repo
# RT_SRC_ROOT (empty on a guest) prefixes every path read from the host's /usr: the host fixtures point it at a fake tree.
# Libraries keep their directory (/usr/lib64/pulseaudio/x stays there), so a RUNPATH still finds them.

rt_init() {
    RT_WORK="$1"
    rm -rf "$RT_WORK"; mkdir -p "$RT_WORK/rt/files" "$RT_WORK/rt/var" "$RT_WORK/rt/usr/bin" "$RT_WORK/rt/usr/lib64" || return 1
    cp "${RT_SRC_ROOT:-}/usr/bin/bash" "$RT_WORK/rt/usr/bin/sh" || return 1
    _rt_libs /usr/bin/bash
}

# The shared libraries the given ELF files load: copied into the runtime at their own path.
_rt_libs() {
    local lib dest
    for lib in $(ldd "$@" 2>/dev/null | awk '$2 == "=>" && $3 ~ /^\// {print $3} $1 ~ /^\// && $2 ~ /^\(/ {print $1}' | sort -u); do
        dest="$lib"
        case "$dest" in /lib64/*) dest="/usr$dest" ;; esac
        case "$dest" in /usr/*) ;; *) echo "rt: $lib is not under /usr" >&2; return 1 ;; esac
        [ -e "$RT_WORK/rt$dest" ] && continue
        mkdir -p "$RT_WORK/rt$(dirname "$dest")" && cp "${RT_SRC_ROOT:-}$dest" "$RT_WORK/rt$dest" || return 1
    done
}

rt_add_program() {
    local p
    for p in "$@"; do
        cp "$p" "$RT_WORK/rt/usr/bin/" || return 1
    done
    _rt_libs "$@"
}

rt_add_tree() {
    local d
    local -a sos
    for d in "$@"; do
        case "$d" in /usr/*) ;; *) echo "rt: $d is not under /usr" >&2; return 1 ;; esac
        mkdir -p "$RT_WORK/rt$d" && cp -a "${RT_SRC_ROOT:-}$d/." "$RT_WORK/rt$d/" || return 1
        # Every shared object of the tree in one ldd call (one per file would be hundreds of processes).
        mapfile -d '' -t sos < <(find "${RT_SRC_ROOT:-}$d" -name '*.so*' -type f -print0)
        [ "${#sos[@]}" -eq 0 ] || _rt_libs "${sos[@]}" || return 1
    done
}

rt_add_python() {
    local py std dyn
    py="$(readlink -f "${RT_SRC_ROOT:-}/usr/bin/python3")" || return 1
    rt_add_program "$py" || return 1
    ln -sf "$(basename "$py")" "$RT_WORK/rt/usr/bin/python3"
    std="$(python3 -I -c 'import sysconfig; print(sysconfig.get_path("stdlib"))')"
    # lib-dynload (_hashlib, select, socket, mmap, fcntl: the probes import them) is DESTSHARED. Fedora's stdlib
    # (/usr/lib64/python3.x) holds it; platstdlib is no use: Fedora's posix_prefix points it at /usr/local, which the
    # image does not have (RUY-1549).
    dyn="$(python3 -I -c 'import sysconfig; print(sysconfig.get_config_var("DESTSHARED") or "")')"
    rt_add_tree "$std" || return 1
    case "$dyn/" in "$std"/*|/) ;; *) rt_add_tree "$dyn" ;; esac
}

rt_export() {
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$rt" "$rt" "$rt" > "$RT_WORK/rt/metadata"
    flatpak build-export --runtime "$RT_WORK/repo" "$RT_WORK/rt" stable >/dev/null 2>&1
}
