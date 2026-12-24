#!/usr/bin/env bash
# What the runtime extension's libraries export (RUY-2200). An app loads them into its own process: a class of ours
# in their symbol tables is called in place of an app's own class of the same name, or the other way round, and the
# app crashes. The kit is built with hidden visibility (shell/kit/CMakeLists.txt), so only what the source marks
# comes out; this reads the built libraries (nm) and fails on every name that is not on the list below. Linux only:
# CI's kit step and scripts/ci-shell-linux.sh run it on the kit they built. It also refuses a library that needs
# QtMultimedia: Qt's sound output aborts an app after a sound server restart (ADR-015 A4.3, RUY-2220).
#   bash scripts/lint-kit-exports.sh <the kit's build folder>
#   bash scripts/lint-kit-exports.sh --self-test     (needs g++)
# Exit code 0 = clean, 1 = findings, or a library or nm is missing.
set -uo pipefail

# The classes, namespaces and functions each library may export.
declare -A allowed=(
    [libruyakit.so]="Format InputSource LanguageLoader RuyaKit Sfx ThemeSource qml_register_types_RuyaKit"
    [libruyakitplugin.so]="qt_plugin_instance qt_plugin_query_metadata_v2"
    [libruyaplatform.so]="qml_register_types_RuyaPlatform"
    [libruyaplatformplugin.so]="qt_plugin_instance qt_plugin_query_metadata_v2"
    [libruyaapphost.so]="RuyaAppHost"
)

# The names in `nm -D --defined-only -C` on stdin that are not among the arguments. What the compiler emits for the
# standard library's and Qt's own templates (weak and unique symbols, the same in every program) is no name of ours.
strangers() {
    awk -v list="$*" '
        BEGIN {n = split(list, a, " "); for (i = 1; i <= n; i++) ok[a[i]] = 1}
        {
            type = $2; name = $0; sub(/^[0-9a-f]+ +[^ ]+ +/, "", name)
            while (sub(/^(vtable for|VTT for|typeinfo name for|typeinfo for|guard variable for|non-virtual thunk to|virtual thunk to) /, "", name)) {}
            own = name; sub(/[^A-Za-z0-9_].*/, "", own)
            if (own in ok) next
            if (type ~ /^[VWu]$/ && (own ~ /^(std|__gnu_cxx|QtPrivate)$/ || name ~ /^(QMetaType|QMetaSequence|QMetaAssociation)::/ || name ~ /^QObject\* \(/)) next
            print name
        }' | sort -u
}

check() { # <build folder>
    local bad=0 lib path names out n
    for lib in "${!allowed[@]}"; do
        path="$(find "$1" -name "$lib" -type f 2>/dev/null | head -1)"
        if [ -z "$path" ]; then echo "    $lib: not found under $1"; bad=1; continue; fi
        if ! names="$(nm -D --defined-only -C "$path")" || [ -z "$names" ]; then echo "    $lib: nm shows no symbol"; bad=1; continue; fi
        # shellcheck disable=SC2086
        if ! out="$(strangers ${allowed[$lib]} <<<"$names")"; then echo "    $lib: its names could not be read (awk or sort failed)"; bad=1; continue; fi
        if grep -aq libQt6Multimedia "$path"; then echo "    $lib needs libQt6Multimedia: the kit plays on its own connection (shell/kit/cues)"; bad=1; fi
        if [ -n "$out" ]; then
            n="$(wc -l <<<"$out")"
            echo "    $lib exports $n names that are not on the list (an app's class of the same name would clash):"
            head -20 <<<"$out" | sed 's/^/      /'
            bad=1
        fi
    done
    [ "$bad" = 0 ] && echo "    ok: the kit's libraries export only what is on the list and need no QtMultimedia"
    return "$bad"
}

self_test() {
    local tmp lib word fails=0 out
    tmp="$(mktemp -d)" || return 1
    trap 'rm -rf "$tmp"' RETURN
    # Each library with one name of its list; the app host also has a class nothing marks, as the cue player's were.
    build() { # <folder> <compiler flags for the app host>
        mkdir -p "$tmp/$1"
        for lib in "${!allowed[@]}"; do
            word="${allowed[$lib]%% *}"
            { echo '#define API __attribute__((visibility("default")))'
              echo "struct API $word {virtual ~$word(); void f();}; $word::~$word() {} void $word::f() {}"
              [ "$lib" = libruyaapphost.so ] && echo 'struct CueMixer {virtual ~CueMixer(); void mix();}; CueMixer::~CueMixer() {} void CueMixer::mix() {}'
            } > "$tmp/lib.cpp"
            # shellcheck disable=SC2086
            g++ -shared -fPIC $2 -o "$tmp/$1/$lib" "$tmp/lib.cpp" || return 1
        done
    }
    want() { # <what> <expected exit code> <text> <folder>
        out="$(check "$tmp/$4")"
        if [ "$?" = "$2" ] && grep -qF "$3" <<<"$out"; then return; fi
        echo "    self-test: $1: want exit $2 and '$3', got: $out"; fails=1
    }
    build hidden "-fvisibility=hidden -fvisibility-inlines-hidden" && build open "" || { echo "    self-test: g++ made no library"; return 1; }
    want "a private class that is not exported" 0 "ok: the kit's libraries export only" hidden
    want "an exported private class" 1 "CueMixer::mix()" open
    cp -r "$tmp/hidden" "$tmp/player"
    echo libQt6Multimedia.so.6 >> "$tmp/player/libruyaapphost.so"
    want "a library that needs QtMultimedia" 1 "libruyaapphost.so needs libQt6Multimedia" player
    awk() { return 2; }
    want "an awk that fails" 1 "names could not be read" hidden
    unset -f awk
    rm "$tmp/hidden/libruyakit.so"
    want "a missing library" 1 "libruyakit.so: not found" hidden
    [ "$fails" = 0 ] && echo "    kit exports self-test: ok (an exported private class, a need for QtMultimedia, a missing library and a failing awk are caught)"
    return "$fails"
}

case "${1:-}" in
--self-test) self_test ;;
""|-*) echo "usage: lint-kit-exports.sh <the kit's build folder> | --self-test"; exit 1 ;;
*) check "$1" ;;
esac
