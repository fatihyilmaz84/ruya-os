#!/usr/bin/env bash
# RUY-2535: runs lasting-sound-proof.py (ADR-074) in a container made from the console's own image, so PipeWire and
# WirePlumber are the ones that ship. Linux with podman, as root; null sinks only, no network while it runs.
#
#   bash scripts/lasting-sound-proof.sh [argument of lasting-sound-proof.py...]
#   bash scripts/lasting-sound-proof.sh --if-changed     everything, unless a full run passed with the same PipeWire,
#                      WirePlumber, PulseAudio (libpulse) and SDL packages in the image and the same sound and proof files (image-chain.sh)
#   RUYA_IMAGE=<image>   default localhost/ruyaos:dev
# The image has no SDL2 but sdl2-compat (SDL3 inside), so the classic one comes from Fedora 41's archive.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
base=${RUYA_IMAGE:-localhost/ruyaos:dev}
name=localhost/ruya-lasting-sound
tag=$name:$(podman image inspect --format '{{.Id}}' "$base" | cut -c1-12)-$(sha256sum "$0" | cut -c1-8)
# One made from an earlier image keeps that image's layers on the disk.
for old in $(podman images --format '{{.Repository}}:{{.Tag}}' "$name"); do
    [ "$old" = "$tag" ] || podman rmi "$old" >/dev/null
done

passed="$here/output/lasting-sound.passed"
# Every file the proof reads, with its hash.
sound_files() {
    (cd "$here" && find image/rootfs/usr/share/pipewire image/rootfs/usr/share/wireplumber scripts/lasting-sound \
        scripts/lasting-sound-proof.py scripts/lasting-sound-proof.sh scripts/with-sound-server.sh -type f -print0 | sort -z | xargs -0 sha256sum)
}
now=''
if [ $# -eq 0 ] || [ "$*" = --if-changed ]; then
    # What a pass is worth: the packages that make the sound, and the files. Each in an assignment of its own: a query that
    # fails ends the script there (set -e does not reach into $(...)), before it can skip the proof or record a pass.
    packages=$(podman run --rm --network=none "$base" rpm -qa 'pipewire*' 'wireplumber*' 'pulseaudio*' 'SDL*' 'sdl*' | sort)
    [ -n "$packages" ] || { echo "FAILED: $base names no sound package" >&2; exit 1; }
    files=$(sound_files)
    now="$packages"$'\n'"$files"
    if [ $# -gt 0 ] && [ -f "$passed" ] && [ "$(cat "$passed")" = "$now" ]; then
        echo "SKIPPED: the proof passed with these packages and files ($(date -r "$passed" '+%F %T'))"
        exit 0
    fi
    set --
fi

if ! podman image exists "$tag"; then
    podman build --network=host -t "$tag" -f - "$(mktemp -d)" <<EOF
FROM $base
RUN dnf -y install --setopt=install_weak_deps=False pulseaudio-utils dbus-daemon SDL3 sdl2-compat
RUN mkdir /opt/sdl2 && cd /opt/sdl2 && \
    curl -fsSLO https://archives.fedoraproject.org/pub/archive/fedora/linux/releases/41/Everything/x86_64/os/Packages/s/SDL2-2.30.3-2.fc41.x86_64.rpm && \
    rpmkeys --import /etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-41-x86_64 && rpmkeys -K SDL2-*.rpm && rpm2cpio SDL2-*.rpm | cpio -idm
# The proof gives the server its configuration itself (with-sound-server.sh), one for each mode: not the image's as well.
RUN rm -rf /usr/share/pipewire/ruya-profile-pulse.conf /usr/share/pipewire/pipewire.conf.d/50-ruya-*.conf \
    /usr/share/wireplumber/wireplumber.conf.d/50-ruya-*.conf /usr/share/wireplumber/scripts/ruya
EOF
fi
podman run --rm "$tag" rpm -q pipewire wireplumber SDL3
nice -n 10 podman run --rm --init --network=none -v "$here:/w:ro" -w /w \
    -e RUYA_SDL2="${RUYA_SDL2-/opt/sdl2/usr/lib64/libSDL2-2.0.so.0}" "$tag" python3 -B scripts/lasting-sound-proof.py "$@"
if [ -n "$now" ]; then
    mkdir -p "${passed%/*}"
    printf '%s\n' "$now" >"$passed"
fi
