#!/usr/bin/env bash
# Sourced by build.sh and test-vm-checks.sh (RUY-1643).
# ruya_first_party_repo: the pre-stage of the image build. flatpak-builder runs bwrap, and `podman build`
# mounts /proc/sys read-only, so bwrap cannot start there (lead-78 gate: "bwrap: cannot open
# /proc/sys/user/max_user_namespaces: Read-only file system"). So the first-party apps and the
# org.ruyaos.Platform extension are built before `podman build`, in a `podman run --privileged` of the
# Containerfile's stage first-party-tools (flatpak-platform plus flatpak-builder), into the git-ignored
# unsigned repository output/flatpak-repo; image/Containerfile's stage first-party bind-mounts it and
# installs from it. One path for CI and image-chain: both run scripts/build.sh.
#   - The SDK (a `build` pin of image/flatpak/pins, 5.4 GiB installed) lives in the named volume
#     ruyaos-flatpak-sdk-<hash of the build pins> mounted as the container's /var/lib/flatpak: it is
#     downloaded once per pin and never enters an image layer. Volumes of older pins are removed after a
#     successful build; `podman volume rm` of the current one makes the next build download it again.
#   - The repository is rebuilt only when its inputs change: the stage image's id (the Fedora base, the
#     pinned runtime, flatpak-builder) and every file under the folders image/flatpak/build-inputs lists
#     (without the host build folders it leaves out). The key is kept beside the
#     repository (output/flatpak-repo.key); a new repository changes the first-party stage's bind mount
#     and so its layer, an unchanged one keeps the whole image cached.
# Runs from the repository root (build.sh cds there). FEDORA_VERSION is passed on like build.sh does.

RUYA_FP_REPO=output/flatpak-repo
RUYA_FP_TOOLS=localhost/ruyaos-cache:first-party-tools
RUYA_FP_VOLUME_PREFIX=ruyaos-flatpak-sdk-

# ruya_first_party_inputs: one "<sha256>  <path>" line per input file, sorted by path.
ruya_first_party_inputs() {
    local line folders=() skip=()
    while read -r line || [[ -n "$line" ]]; do
        case "$line" in
            '' | '#'*) ;;
            '!'*) skip+=(-path "${line#!}" -prune -o) ;;
            *) folders+=("$line") ;;
        esac
    done < image/flatpak/build-inputs || return 1
    [[ ${#folders[@]} -gt 0 ]] || { echo "first-party repo: image/flatpak/build-inputs lists no folder" >&2; return 1; }
    find "${folders[@]}" "${skip[@]}" -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum -- || return 1
    # This file too: a changed `podman run` must rebuild the repository.
    sha256sum -- "${BASH_SOURCE[0]}"
}

# ruya_first_party_volume: the SDK volume's name for the current build pins.
ruya_first_party_volume() {
    echo "${RUYA_FP_VOLUME_PREFIX}$(grep -E '^[^#[:space:]]+[[:space:]]+build[[:space:]]' image/flatpak/pins | LC_ALL=C sort | sha256sum | cut -c1-12)"
}

ruya_first_party_repo() {
    local key volume v
    echo "first-party repo: building the stage first-party-tools"
    podman build --target first-party-tools \
        ${FEDORA_VERSION:+--build-arg "FEDORA_VERSION=${FEDORA_VERSION}"} \
        -f image/Containerfile -t "$RUYA_FP_TOOLS" . || return 1
    key="$({ podman image inspect --format '{{.Id}}' "$RUYA_FP_TOOLS" && ruya_first_party_inputs; } | sha256sum | cut -c1-64)" || return 1
    if [[ -f "$RUYA_FP_REPO/config" && "$(cat "$RUYA_FP_REPO.key" 2>/dev/null)" == "$key" ]]; then
        echo "first-party repo: unchanged inputs, keeping $RUYA_FP_REPO"
        return 0
    fi
    volume="$(ruya_first_party_volume)"
    rm -rf "$RUYA_FP_REPO" "$RUYA_FP_REPO.key"
    mkdir -p "$RUYA_FP_REPO"
    echo "first-party repo: flatpak-builder into $RUYA_FP_REPO (SDK in the volume $volume)"
    # --privileged: bwrap needs a writable /proc/sys and new namespaces. The tree is read-only; only the
    # repository and the SDK volume are written.
    podman run --rm --privileged \
        -v "$volume:/var/lib/flatpak" \
        -v "$PWD:/src/tree:ro" \
        -v "$PWD/$RUYA_FP_REPO:/repo" \
        "$RUYA_FP_TOOLS" bash -c 'set -e
            b=/src/tree/image/flatpak
            bash "$b/build-installation.sh" sdk "$b/pins"
            bash "$b/build-installation.sh" build "$b/first-party" /src/tree /repo' || return 1
    [[ -f "$RUYA_FP_REPO/config" ]] || { echo "first-party repo: $RUYA_FP_REPO has no repository after the build" >&2; return 1; }
    echo "$key" > "$RUYA_FP_REPO.key"
    while read -r v; do
        [[ "$v" == "$RUYA_FP_VOLUME_PREFIX"* && "$v" != "$volume" ]] || continue
        echo "first-party repo: removing the SDK volume of an older pin, $v"
        podman volume rm "$v" >/dev/null || return 1
    done < <(podman volume ls --format '{{.Name}}')
    echo "first-party repo: $RUYA_FP_REPO ready ($(du -sh "$RUYA_FP_REPO" | cut -f1))"
}
