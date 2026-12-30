#!/usr/bin/env bash
# The image's own Flatpak installation `ruyaos` (ADR-048 A15.6, ADR-015 A1.2 and A2; RUY-1643): the KDE
# runtime and its GL extension from Fedora, our runtime org.ruyaos.BasePlatform (ADR-015 A5, RUY-2549),
# the org.ruyaos.Platform extension and the first-party apps, built at image build time into the folder that image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf
# names (Path=), read-only on the console and with no remote. Run by three stages of image/Containerfile
# and by the pre-stage of scripts/build.sh (scripts/lib-flatpak-repo.sh: flatpak-builder needs bwrap,
# which cannot start inside `podman build`); the final image only copies the stages' results (it never
# runs flatpak: that would write /var).
#
#   build-installation.sh check-pins <pins>
#       only the pin file's grammar (image/flatpak/pins: `<ref> <ship|build> <image>` lines).
#   build-installation.sh platform <pins> <list>            stage flatpak-platform
#       installs every `ship` ref from Fedora's OCI image by its pinned digest into the ruyaos
#       installation, deletes every remote, checks the installation (assert) and writes the tree's list
#       (list) to <list>, the base the first-party stage's delta is measured against.
#   build-installation.sh runtime <pins> <repo> <list> <out> <new list>      stage flatpak-runtime
#       installs our runtime from <repo> (the stage base-runtime's, its one ref), checks the installation, writes
#       the delta since <list> to <out> and the whole tree's list to <new list>, the first-party stage's base.
#   build-installation.sh sdk <pins>                        build.sh's pre-stage
#       installs every `build` ref (the SDK) the same way into the system installation
#       ($FLATPAK_SYSTEM_DIR, default /var/lib/flatpak: there the pre-stage's named volume, never an
#       image layer); a ref already deployed there is kept (the volume is named by the build pins).
#   build-installation.sh build <first-party> <tree> <repo> build.sh's pre-stage
#       runs flatpak-builder on each manifest <first-party> names (paths under <tree>) into the
#       unsigned local repository <repo> (output/flatpak-repo), then updates its summary.
#   build-installation.sh install <pins> <repo> <manager-apps> <list> <out> <baseline>   stage first-party
#       (<repo> is output/flatpak-repo, bind-mounted) installs every ref of <repo> (the apps and the org.ruyaos.Platform extension) into the ruyaos
#       installation from file:// without GPG (the image's signature covers the result), deletes every
#       remote, writes the reserved refs (below), checks the installation against the pins, <repo>,
#       <manager-apps> and the reserved refs, then writes the delta to <out>: only what is new or
#       changed since <list>, so the runtimes stay layers of their own, and the reserved refs to
#       <out>/usr/share/ruyaos/flatpak/reserved-refs.
#   build-installation.sh assert <root> <refs> [<manager-apps> [<reserved-refs> <baseline>]]
#       the checks alone, on any tree (scripts/test-vm-checks.sh runs them on host fixtures): no
#       remote, no [remote section in repo/config, no overrides/ folder (an installation's own
#       overrides are ignored, ADR-048 A15 amendment (a)), nothing in repo/tmp or .removed, nothing
#       group- or world-writable, setuid or setgid, exactly the refs of the file <refs> installed, each
#       app's runtime installed; with an org.ruyaos.Platform ref, its two QML modules and libraries,
#       and every app's extension point and empty /app/ruyaos mountpoint; every id of <manager-apps>
#       installed (an app of NOT_BUILT must not be: its line goes with the app's ticket); <reserved-refs> is exactly what the tree makes (re-derived, never read back).
#
# The reserved refs (ADR-048 A15 amendment (l).6 and (m), RUY-1668; read by ruya_flatpak::reserved,
# which ruya-store holds every deploy to): sorted LF lines, made from the tree. `name <id>` for every
# ref of the installation; for every extension point an app or runtime of it declares
# ([Extension <id>] in its metadata), `name <id>` and `prefix <id>.` when the image owns it (under
# org.ruyaos. or org.fedoraproject.), `flathub <id>.` when <baseline> (image/security-baseline.json)
# lists it in flatpak_shared_extension_points; any other point, or a ref outside the owned
# namespaces, fails the build and is named (reserving it would refuse it to every store app).
#   build-installation.sh list <root>
#   build-installation.sh delta <root> <list> <out>
#       the tree's list (path, type, mode, owner, link target, SHA-256), and the delta of <root> since
#       <list> copied to <out><root> with the folders above each entry; a path that <list> has and
#       <root> lost fails (a layer on top cannot remove a file of the layer below).
# Every time in what `platform`, `runtime` and `install` leave for the final image is 0, as ostree has it on the
# console: the same content is the same layer, which an update does not download again.
set -euo pipefail
umask 022

CONF="${RUYA_FLATPAK_CONF:-/etc/flatpak/installations.d/ruyaos.conf}"
INSTALLATION=ruyaos
EXTENSION=org.ruyaos.Platform
BASE_RUNTIME=org.ruyaos.BasePlatform
# Apps of manager-apps whose door is built and which are not in the image yet: the Saves app (RUY-2214).
NOT_BUILT="org.ruyaos.Saves"
# Where the console reads the reserved refs (ruya_flatpak::reserved::RESERVED_REFS).
RESERVED_REFS=/usr/share/ruyaos/flatpak/reserved-refs
TAB="$(printf '\t')"
NL='
'

die() { echo "build-installation: $*" >&2; exit 1; }
say() { echo "build-installation: $*"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# installation_root: the one Path= of ruyaos.conf.
installation_root() {
    local n
    [ -f "$CONF" ] || die "$CONF: no such file"
    n="$(grep -c '^Path=' "$CONF" || true)"
    [ "$n" = 1 ] || die "$CONF: $n lines Path= (exactly one wanted)"
    sed -n 's/^Path=//p' "$CONF"
}

# --- pins ---------------------------------------------------------------------------------------

pin_lines() { grep -Ev '^(#.*|[[:space:]]*)$' "$1" || true; }

# check_pins <pins>: LF only; three fields per line; a runtime ref for x86_64, used once; ship or build;
# an image of registry.fedoraproject.org by its manifest digest (ADR-015 A2.1: Fedora's runtime); at
# least one ship and one build ref.
check_pins() {
    local pins="$1" ref use image rest seen=" " ships=0 builds=0
    [ -f "$pins" ] || die "$pins: no such file"
    [ "$(tr -cd '\r' < "$pins" | wc -c)" = 0 ] || die "$pins: carriage return: the pin file is LF only"
    while read -r ref use image rest; do
        [ -n "$image" ] && [ -z "$rest" ] || die "$pins: not three fields: $ref $use $image $rest"
        [[ "$ref" =~ ^runtime/[A-Za-z0-9_.-]+/x86_64/[A-Za-z0-9_.-]+$ ]] || die "$pins: not a runtime ref for x86_64: $ref"
        case "$use" in
            ship) ships=$((ships + 1)) ;;
            build) builds=$((builds + 1)) ;;
            *) die "$pins: $ref: use is '$use', not ship or build" ;;
        esac
        [[ "$image" =~ ^registry\.fedoraproject\.org/[a-z0-9._/-]+@sha256:[0-9a-f]{64}$ ]] ||
            die "$pins: $ref: not a registry.fedoraproject.org image by digest: $image"
        case "$seen" in *" $ref "*) die "$pins: $ref is pinned twice" ;; esac
        seen="$seen$ref "
    done < <(pin_lines "$pins")
    [ "$ships" -gt 0 ] || die "$pins: no ship ref"
    [ "$builds" -gt 0 ] || die "$pins: no build ref (the SDK)"
}

# pins_of <pins> <use>: "<ref> <image>" for each ref of that use.
pins_of() {
    local ref use image
    while read -r ref use image; do
        if [ "$use" = "$2" ]; then echo "$ref $image"; fi
    done < <(pin_lines "$1")
}

# install_image <installation option> <ref> <image> <dir of that installation>: one pinned ref. The
# image carries its ref in a label; another ref than the pinned one fails. Triggers are off (an empty
# FLATPAK_TRIGGERSDIR): they only write the desktop, MIME and icon caches into exports/, which nothing on
# the console reads (ruya-library and ruya_flatpak read the exported .desktop links and each app's own
# files), and they need bwrap, so the result would depend on the build host.
install_image() {
    local option="$1" ref="$2" image="$3" root="$4"
    say "$ref from docker://$image"
    mkdir -p "$work/no-triggers"
    FLATPAK_TRIGGERSDIR="$work/no-triggers" flatpak install "$option" --noninteractive --no-related --no-deps \
        --image "docker://$image"
    [ -d "$root/$ref/active" ] || die "docker://$image did not install $ref (it carries another ref)"
}

# drop_remotes: delete every remote of the ruyaos installation (image origins, the first-party repo).
drop_remotes() {
    local r
    while read -r r; do
        [ -n "$r" ] || continue
        say "deleting the remote $r"
        flatpak remote-delete --installation="$INSTALLATION" --force "$r"
    done < <(flatpak remotes --installation="$INSTALLATION" --show-disabled --columns=name)
}

# clean_tmp <root>: ostree's scratch space (repo/tmp: staging folders and caches of a finished
# transaction) is emptied; the folder stays, ostree expects it.
clean_tmp() {
    [ ! -d "$1/repo/tmp" ] || find "$1/repo/tmp" -mindepth 1 -delete
}

# --- checks -------------------------------------------------------------------------------------

# installed_refs <root>: every deployed ref of the installation, sorted.
installed_refs() {
    local d
    for d in "$1"/app/*/*/* "$1"/runtime/*/*/*; do
        if [ -d "$d/active" ]; then echo "${d#"$1"/}"; fi
    done | LC_ALL=C sort
}

# ids_of <manager-apps>: the ids, the first word of each line that is not blank and no comment.
ids_of() { awk '!/^[[:space:]]*(#|$)/ { print $1 }' "$1"; }

# shared_points <baseline>: security-baseline.json's flatpak_shared_extension_points, one per line.
shared_points() {
    [ -f "$1" ] || die "$1: no such file"
    python3 -I -c 'import json, sys
sys.stdout.reconfigure(newline="\n")
points = json.load(open(sys.argv[1], encoding="utf-8")).get("flatpak_shared_extension_points")
if not isinstance(points, list) or not all(isinstance(p, str) for p in points):
    sys.exit("no list of strings flatpak_shared_extension_points")
for p in points:
    print(p)' "$1" || die "$1: cannot read flatpak_shared_extension_points"
}

# owned <id>: is it in a namespace the image owns (its refs and extension points)?
owned() { case "$1" in org.ruyaos.* | org.fedoraproject.*) return 0 ;; *) return 1 ;; esac; }

# reserved_lines <root> <baseline>: the reserved refs the tree makes (the comment at the top).
reserved_lines() {
    local root="$1" shared ref id point
    shared="$(shared_points "$2")"
    : > "$work/reserved.lines"
    while read -r ref; do
        id="${ref#*/}"; id="${id%%/*}"
        owned "$id" || die "$ref: a ref outside org.ruyaos. and org.fedoraproject. (reserving it would refuse it to every store app, ADR-048 A15 amendment (m))"
        [ -f "$root/$ref/active/metadata" ] || die "$ref: no metadata"
        echo "name $id" >> "$work/reserved.lines"
        while read -r point; do
            if owned "$point"; then
                printf 'name %s\nprefix %s.\n' "$point" "$point" >> "$work/reserved.lines"
            elif grep -Fqx -e "$point" <<<"$shared"; then
                echo "flathub $point." >> "$work/reserved.lines"
            else
                die "$ref declares the extension point $point, which the image neither owns (org.ruyaos., org.fedoraproject.) nor shares (security-baseline.json flatpak_shared_extension_points): ADR-048 A15 amendment (m)"
            fi
        done < <(sed -n 's/^\[Extension \([^]@]*\)\(@[^]]*\)\{0,1\}\]$/\1/p' "$root/$ref/active/metadata")
    done < <(installed_refs "$root")
    LC_ALL=C sort -u "$work/reserved.lines"
}

assert_installation() {
    local root="$1" want="$2" apps="${3:-}" reserved="${4:-}" baseline="${5:-}" problems=() remotes bad got wantlist ref id meta rt ext d
    [ -d "$root/repo" ] || die "$root: no Flatpak installation (no repo/)"
    remotes="$(flatpak remotes --installation="$INSTALLATION" --show-disabled --columns=name)"
    [ -z "$remotes" ] || problems+=("remotes left: $(echo $remotes)")
    ! grep -q '^\[remote ' "$root/repo/config" 2>/dev/null || problems+=("repo/config still has a [remote section")
    [ ! -e "$root/overrides" ] && [ ! -L "$root/overrides" ] ||
        problems+=("an overrides/ folder (an installation's own overrides are ignored, ADR-048 A15 amendment (a): none ships)")
    # ostree re-creates the empty folder repo/tmp/cache whenever flatpak opens the repository (the
    # asserts' own `flatpak` calls do): it is the only thing allowed there, and it stays empty.
    [ -z "$(find "$root/repo/tmp" -mindepth 1 -not -path "$root/repo/tmp/cache" -print -quit 2>/dev/null)" ] ||
        problems+=("repo/tmp is not empty")
    [ -z "$(find "$root/.removed" -mindepth 1 -print -quit 2>/dev/null)" ] || problems+=(".removed is not empty")
    bad="$(find "$root" ! -type l -perm /6022 -print | head -5 || true)"
    [ -z "$bad" ] || problems+=("group- or world-writable, setuid or setgid: $(echo $bad)")
    got="$(installed_refs "$root")"
    wantlist="$(grep -v '^[[:space:]]*$' "$want" | LC_ALL=C sort -u)"
    [ "$got" = "$wantlist" ] || problems+=("installed refs [$(echo $got)] are not the expected [$(echo $wantlist)]")
    while read -r ref; do
        case "$ref" in
            app/*) ;;
            *) continue ;;
        esac
        meta="$root/$ref/active/metadata"
        [ -f "$meta" ] || { problems+=("$ref: no metadata"); continue; }
        rt="$(sed -n 's/^runtime=//p' "$meta" | head -1)"
        [ -d "$root/runtime/$rt/active" ] || problems+=("$ref: its runtime $rt is not installed")
        if grep -q "^runtime/$EXTENSION/" <<<"$wantlist"; then
            grep -Fqx "[Extension $EXTENSION]" "$meta" || problems+=("$ref: no [Extension $EXTENSION] point")
            d="$root/$ref/active/files/ruyaos"
            [ -d "$d" ] && [ -z "$(find "$d" -mindepth 1 -print -quit)" ] ||
                problems+=("$ref: /app/ruyaos is not an empty folder (the extension's mountpoint, ADR-015 A2.2)")
        fi
    done <<<"$wantlist"
    for ext in $(grep "^runtime/$EXTENSION/" <<<"$wantlist" || true); do
        for d in qml/RuyaKit/qmldir qml/RuyaPlatform/qmldir lib/libruyakit.so lib/libruyaplatform.so lib/libruyaapphost.so share/sounds/dreamglass/theme.json; do
            [ -e "$root/$ext/active/files/$d" ] || problems+=("$ext: no $d")
        done
        # An app that plays only the console's cues must not load Qt's sound output (ADR-015 A4.3 second amendment). A
        # library names what it needs as text; this stage has no readelf.
        ! grep -aqs libQt6Multimedia "$root/$ext/active/files/lib/libruyaapphost.so" ||
            problems+=("$ext: lib/libruyaapphost.so needs libQt6Multimedia")
    done
    if [ -n "$apps" ]; then
        [ -f "$apps" ] || die "$apps: no such file"
        while read -r id; do
            if [ -f "$root/app/$id/current/active/metadata" ]; then
                case " $NOT_BUILT " in *" $id "*) problems+=("$id is installed: take it off NOT_BUILT") ;; esac
            else
                case " $NOT_BUILT " in *" $id "*) ;; *) problems+=("$id (in $(basename "$apps")) is not installed") ;; esac
            fi
        done < <(ids_of "$apps")
    fi
    if [ -n "$reserved" ]; then
        [ -f "$reserved" ] || die "$reserved: no such file"
        reserved_lines "$root" "$baseline" > "$work/reserved.want"
        # sha256sum, not cmp: the build stage has coreutils only (no diffutils), and 0.0.118 died on `cmp`.
        if [ "$(sha256sum < "$work/reserved.want")" != "$(sha256sum < "$reserved")" ]; then
            got="$(LC_ALL=C comm -23 "$work/reserved.want" <(LC_ALL=C sort -u "$reserved"))"
            [ -z "$got" ] || problems+=("$(basename "$reserved") lacks: $(echo "$got" | tr '\n' ',' | sed 's/,$//')")
            got="$(LC_ALL=C comm -13 "$work/reserved.want" <(LC_ALL=C sort -u "$reserved"))"
            [ -z "$got" ] || problems+=("$(basename "$reserved") has lines the tree does not make: $(echo "$got" | tr '\n' ',' | sed 's/,$//')")
            [ "${#problems[@]}" -gt 0 ] || problems+=("$(basename "$reserved") is not the tree's sorted LF lines")
        fi
    fi
    if [ "${#problems[@]}" -gt 0 ]; then
        printf 'build-installation: %s: %s\n' "$root" "${problems[@]}" >&2
        exit 1
    fi
    say "$root: $(echo "$got" | grep -c .) ref(s), no remote, read-only clean"
}

# --- the delta layer ----------------------------------------------------------------------------

# list_tree <root>: one line per path below <root>, sorted: path, type, mode, uid:gid, link target,
# SHA-256 (files) or - . A path with a tab or a newline fails: the list could not hold it.
list_tree() {
    local root="$1"
    [ -z "$(cd "$root" && find . \( -name "*$TAB*" -o -name "*$NL*" \) -print -quit)" ] ||
        die "$root: a path with a tab or a newline"
    (cd "$root" && find . -mindepth 1 -printf '%P\t%y\t%m\t%U:%G\t%l\n') | LC_ALL=C sort -t "$TAB" -k1,1 > "$work/meta"
    (cd "$root" && find . -type f -printf '%P\0' | xargs -0 -r sha256sum --zero --) |
        sed -z -E 's/^([0-9a-f]{64}) [ *](.*)$/\2\t\1/' | tr '\0' '\n' | LC_ALL=C sort -t "$TAB" -k1,1 > "$work/sums"
    LC_ALL=C join -t "$TAB" -a 1 -e - -o '0,1.2,1.3,1.4,1.5,2.2' "$work/meta" "$work/sums" | LC_ALL=C sort
}

# no_times <tree>: every time in it is 0. It comes after the last write: a folder's time changes with what is put into it.
no_times() { find "$1" -exec touch -h -d @0 {} +; }

delta() {
    local root="$1" base="$2" out="$3" gone p n
    [ -f "$base" ] || die "$base: no such list"
    list_tree "$root" > "$work/after"
    gone="$(LC_ALL=C comm -23 <(cut -f1 "$base" | LC_ALL=C sort) <(cut -f1 "$work/after" | LC_ALL=C sort))"
    [ -z "$gone" ] || die "$root lost paths of the layer below, which a layer on top cannot remove: $(echo $gone | cut -c1-400)"
    LC_ALL=C comm -13 <(LC_ALL=C sort "$base") "$work/after" | cut -f1 > "$work/changed"
    # Each entry with every folder above it, so the layer keeps their modes and owners.
    while IFS= read -r p; do
        echo "$p"
        while [ "$p" != "${p%/*}" ]; do p="${p%/*}"; echo "$p"; done
    done < "$work/changed" | { cat; echo .; } | LC_ALL=C sort -u > "$work/entries"
    n="$(grep -c . "$work/changed" || true)"
    mkdir -p "$out$root"
    (cd "$root" && tar --no-recursion --verbatim-files-from -T "$work/entries" -cf -) | tar -C "$out$root" -xpf - --numeric-owner
    no_times "$out"
    say "delta: $n new or changed path(s) of $root, $(du -sh "$out" | cut -f1) in $out"
}

# --- the stages ---------------------------------------------------------------------------------

platform() {
    local pins="$1" list="$2" root ref image
    check_pins "$pins"
    root="$(installation_root)"
    while read -r ref image; do
        install_image --installation="$INSTALLATION" "$ref" "$image" "$root"
    done < <(pins_of "$pins" ship)
    drop_remotes
    clean_tmp "$root"
    pins_of "$pins" ship | cut -d' ' -f1 > "$work/want"
    assert_installation "$root" "$work/want"
    mkdir -p "$(dirname "$list")"
    list_tree "$root" > "$list"
    no_times "$root"
    say "$root: $(du -sh "$root" | cut -f1), listed in $list"
}

sdk() {
    local pins="$1" ref image root="${FLATPAK_SYSTEM_DIR:-/var/lib/flatpak}"
    check_pins "$pins"
    while read -r ref image; do
        if [ -d "$root/$ref/active" ]; then
            say "$ref: already deployed in $root"
            continue
        fi
        install_image --system "$ref" "$image" "$root"
    done < <(pins_of "$pins" build)
}

build() {
    local list="$1" tree="$2" repo="$3" manifest n=0 state=/var/tmp/ruyaos-flatpak-builder app=/var/tmp/ruyaos-flatpak-app
    command -v flatpak-builder >/dev/null || die "no flatpak-builder"
    [ -f "$list" ] || die "$list: no such file"
    while IFS= read -r manifest; do
        [[ "$manifest" == '#'* || "$manifest" =~ ^[[:space:]]*$ ]] && continue
        [ -f "$tree/$manifest" ] || die "$list: $manifest: no such manifest under $tree"
        say "flatpak-builder $manifest"
        # No rofiles-fuse: a build container has no /dev/fuse.
        flatpak-builder --disable-rofiles-fuse --disable-updates --force-clean \
            --state-dir="$state" --repo="$repo" "$app" "$tree/$manifest"
        n=$((n + 1))
    done < "$list"
    [ "$n" -gt 0 ] || die "$list names no manifest"
    flatpak build-update-repo "$repo"
    rm -rf "$state" "$app"
}

# repo_refs <repo>: add the local repository as the remote ruyaos-first-party and set `refs` to every ref it holds.
repo_refs() {
    local repo="$1"
    # The repository is an archive repo: a file's mode lives in the object's content, never in the
    # object file's own mode. A build that made it on a filesystem without Unix modes (WSL on NTFS:
    # every file rwxrwxrwx) would still hand those modes to the installation's metadata objects, and
    # the assert below refuses them. A copy with normal modes (the repository is a few MB) is the one
    # place that makes the result independent of where the pre-stage wrote it.
    cp -r --no-preserve=mode "$repo" "$work/repo"
    chmod -R u=rwX,go=rX "$work/repo"
    repo="$work/repo"
    flatpak remote-add --installation="$INSTALLATION" --no-gpg-verify ruyaos-first-party "file://$repo"
    mapfile -t refs < <(flatpak remote-ls --installation="$INSTALLATION" --all --columns=ref ruyaos-first-party | LC_ALL=C sort -u)
    [ "${#refs[@]}" -gt 0 ] || die "$repo holds no ref"
}

# install_refs <root>: install `refs` from that remote, then delete it.
install_refs() {
    say "installing ${refs[*]}"
    mkdir -p "$work/no-triggers"
    FLATPAK_TRIGGERSDIR="$work/no-triggers" flatpak install --installation="$INSTALLATION" --noninteractive \
        --no-related --no-deps ruyaos-first-party "${refs[@]}"
    drop_remotes
    clean_tmp "$1"
}

base_runtime() {
    local pins="$1" repo="$2" list="$3" out="$4" newlist="$5" root refs=()
    check_pins "$pins"
    root="$(installation_root)"
    repo_refs "$repo"
    [[ "${#refs[@]}" = 1 && "${refs[0]}" == "runtime/$BASE_RUNTIME/x86_64/"* ]] ||
        die "$repo: holds ${refs[*]}, not only the runtime $BASE_RUNTIME"
    install_refs "$root"
    { pins_of "$pins" ship | cut -d' ' -f1; echo "${refs[0]}"; } > "$work/want"
    assert_installation "$root" "$work/want"
    delta "$root" "$list" "$out"
    list_tree "$root" > "$newlist"
}

install_first_party() {
    local pins="$1" repo="$2" apps="$3" list="$4" out="$5" baseline="$6" root ref base refs=()
    check_pins "$pins"
    [ -f "$repo/config" ] ||
        die "$repo: no Flatpak repository (scripts/build.sh builds output/flatpak-repo before podman build; a plain podman build has none)"
    root="$(installation_root)"
    base="$(installed_refs "$root" | grep "^runtime/$BASE_RUNTIME/")" || die "$root: $BASE_RUNTIME is not installed (the stage flatpak-runtime)"
    repo_refs "$repo"
    for ref in "${refs[@]}"; do
        case "$ref" in
            app/*/x86_64/* | "runtime/$EXTENSION/x86_64/"*) ;;
            *) die "$repo: $ref is neither an app nor the $EXTENSION extension (a Locale, Debug or Sources ref the manifests should not make)" ;;
        esac
    done
    install_refs "$root"
    { pins_of "$pins" ship | cut -d' ' -f1; printf '%s\n' "$base" "${refs[@]}"; } > "$work/want"
    reserved_lines "$root" "$baseline" > "$work/reserved-refs"
    assert_installation "$root" "$work/want" "$apps" "$work/reserved-refs" "$baseline"
    # Before the delta, which sets the times of all of <out>.
    mkdir -p "$out$(dirname "$RESERVED_REFS")"
    cp "$work/reserved-refs" "$out$RESERVED_REFS"
    chmod 0644 "$out$RESERVED_REFS"
    delta "$root" "$list" "$out"
    say "$RESERVED_REFS: $(grep -c . "$out$RESERVED_REFS") line(s)"
}

[ "$#" -ge 1 ] || die "usage: build-installation.sh check-pins|platform|runtime|sdk|build|install|assert|list|delta ..."
cmd="$1"; shift
case "$cmd:$#" in
    check-pins:1) check_pins "$1"; say "$1: ok" ;;
    platform:2) platform "$@" ;;
    runtime:5) base_runtime "$@" ;;
    sdk:1) sdk "$@" ;;
    build:3) build "$@" ;;
    install:6) install_first_party "$@" ;;
    assert:2 | assert:3 | assert:5) assert_installation "$@" ;;
    list:1) list_tree "$1" ;;
    delta:3) delta "$@" ;;
    *) die "unknown command or wrong number of arguments: $cmd ($# argument(s))" ;;
esac
