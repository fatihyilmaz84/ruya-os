#!/usr/bin/env bash
# RUY-2535: runs lasting-sound-proof.py (ADR-074) in a container made from the console's own image, so PipeWire and
# WirePlumber are the ones that ship. Linux with podman, as root; null sinks only, no network while it runs.
#
#   bash scripts/lasting-sound-proof.sh [argument of lasting-sound-proof.py...]
#   RUYA_IMAGE=<image>   default localhost/ruyaos:dev
# The image has no SDL2 but sdl2-compat (SDL3 inside), so the classic one comes from Fedora 41's archive.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
base=${RUYA_IMAGE:-localhost/ruyaos:dev}
tag=localhost/ruya-lasting-sound:$(podman image inspect --format '{{.Id}}' "$base" | cut -c1-12)-$(sha256sum "$0" | cut -c1-8)
if ! podman image exists "$tag"; then
    podman build --network=host -t "$tag" -f - "$(mktemp -d)" <<EOF
FROM $base
RUN dnf -y install --setopt=install_weak_deps=False pulseaudio-utils dbus-daemon SDL3 sdl2-compat
RUN mkdir /opt/sdl2 && cd /opt/sdl2 && \
    curl -fsSLO https://archives.fedoraproject.org/pub/archive/fedora/linux/releases/41/Everything/x86_64/os/Packages/s/SDL2-2.30.3-2.fc41.x86_64.rpm && \
    rpmkeys --import /etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-41-x86_64 && rpmkeys -K SDL2-*.rpm && rpm2cpio SDL2-*.rpm | cpio -idm
EOF
fi
podman run --rm "$tag" rpm -q pipewire wireplumber SDL3
exec nice -n 10 podman run --rm --init --network=none -v "$here:/w:ro" -w /w \
    -e RUYA_SDL2="${RUYA_SDL2-/opt/sdl2/usr/lib64/libSDL2-2.0.so.0}" "$tag" python3 -B scripts/lasting-sound-proof.py "$@"
