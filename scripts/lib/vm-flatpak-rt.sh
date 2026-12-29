#!/usr/bin/env bash
# The test runtime of the VM checks' Flatpak fixtures (RUY-1515), sourced by vm-platform-check.sh,
# vm-session-check.sh, vm-x11-check.sh and scripts/spikes/rom-fd/spike-check.sh: one place that builds it.
# Below it, the readers of a running instance's record (fp_*, RUY-1644).
# A fixture carries what it runs. It never reaches the image's /usr through the host-os filesystem token, because the
# image's global override denies that token (ADR-048 A15 (i) point 5) and lint-vm-checks.ps1 refuses it.
#
# The caller sets $rt (the runtime id) and, for rt_export, nothing else: the repository is $RT_WORK/repo.
#   rt_init <work>        a fresh <work> with the runtime's /usr: bash as sh, and the libraries it loads
#   rt_add_program <path>...   each program into /usr/bin, and its ldd closure
#   rt_add_tree <dir>...  each directory (under /usr) at the same path in the runtime, and the ldd closure of
#                         every *.so* in it (Qt plugins, Python's lib-dynload)
#   rt_add_library <path>...  each shared library (under /usr) that a program loads by name, at its own path, and its ldd closure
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

rt_add_library() {
    local l
    for l in "$@"; do
        case "$l" in /usr/*) ;; *) echo "rt: $l is not under /usr" >&2; return 1 ;; esac
        mkdir -p "$RT_WORK/rt$(dirname "$l")" && cp "${RT_SRC_ROOT:-}$l" "$RT_WORK/rt$l" || return 1
        _rt_libs "${RT_SRC_ROOT:-}$l" || return 1
    done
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

# The record Flatpak keeps of a running instance (RUY-1644, ADR-048 A15.6): $XDG_RUNTIME_DIR/.flatpak/<instance>/info is
# the /.flatpak-info the sandbox sees, with the paths it was started from, and bwrapinfo.json beside it names the
# sandbox's first process. Read from the host, as root, by the checks that ask which installation an app ran from
# (vm-session-check.sh duplicate-id, vm-platform-check.sh imageinst).
#   fp_instance_dir <runtime dir> <app id>    the newest running instance's folder ($1/.flatpak/<instance>), nothing when none
#   fp_launch_dir <runtime dir> <app id> <not> <seconds> [app]
#                                             the folder of the instance a launch made: the newest one that is not <not>
#                                             (the newest before the launch: Flatpak keeps a dead instance's folder until its
#                                             next run, and a launch may answer before its folder is written, RUY-1722),
#                                             with "app" also once the sandbox runs the app (fp_app_pid); waits up to
#                                             <seconds> (1 s steps), nothing when none came
#   fp_info_key <info file> <section> <key>   a key's value ("" when the section or the key is not there)
#   fp_child_pid <instance folder>            the sandbox's first process (bwrapinfo.json's child-pid), "" until bwrap has
#                                             written it. It is bwrap's own process in the sandbox's namespaces: same root,
#                                             but an empty environment, and the app runs as its child
#   fp_app_pid <instance folder>              the process that runs the app: the first child of child-pid, once it has
#                                             exec'd the app (its environment is not empty: Flatpak gives the app its
#                                             environment through bwrap at that exec, RUY-1723); "" before that and once it
#                                             is gone. Reads processes in ${FP_PROC:-/proc} (the host fixtures fake it)
#   fp_ran_from <info file> <app id> <root>   problems, one a line, with where the instance's app was started from:
#                                             nothing when its app-path is below <root>/app/<app id>/ (the installation's root)
fp_instance_dir() {
    local f
    for f in $(ls -1t "$1"/.flatpak/*/info 2>/dev/null); do
        if [ "$(fp_info_key "$f" Application name)" = "$2" ]; then dirname "$f"; return 0; fi
    done
    return 0
}

fp_launch_dir() {
    local n=0 dir
    while :; do
        dir="$(fp_instance_dir "$1" "$2")"
        if [ -n "$dir" ] && [ "$dir" != "$3" ] && { [ "${5:-}" != app ] || [ -n "$(fp_app_pid "$dir")" ]; }; then
            echo "$dir"; return 0
        fi
        [ "$n" -lt "$4" ] || return 0
        sleep 1; n=$((n + 1))
    done
}

fp_info_key() {
    awk -v s="[$2]" -v k="$3" '/^\[/ { in_s = ($0 == s); next } in_s && index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$1" 2>/dev/null
}

fp_child_pid() {
    sed -n 's/.*"child-pid" *: *\([0-9][0-9]*\).*/\1/p' "$1/bwrapinfo.json" 2>/dev/null | head -1
}

# The kernel lists a process's children in the order they were made, a reparented orphan after them: the first is the one
# bwrap started. A procfs file reports size 0, so the environment is read, not tested with -s.
fp_app_pid() {
    local proc="${FP_PROC:-/proc}" cpid apid
    cpid="$(fp_child_pid "$1")"
    [ -n "$cpid" ] || return 0
    apid="$(awk '{print $1; exit}' "$proc/$cpid/task/$cpid/children" 2>/dev/null)"
    [ -n "$apid" ] && [ -n "$(tr -d '\0' < "$proc/$apid/environ" 2>/dev/null | head -c 1)" ] && echo "$apid"
    return 0
}

fp_ran_from() {
    local app_path
    app_path="$(fp_info_key "$1" Instance app-path)"
    case "$app_path" in
    "$3/app/$2/"*) ;;
    "") echo "the instance record has no app-path" ;;
    *) echo "app-path is '$app_path', not below $3/app/$2/" ;;
    esac
}
