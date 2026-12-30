#!/usr/bin/env bash
# RPM Fusion free + nonfree (ADR-009: ship all codecs and drivers).
# mirrors.rpmfusion.org sends every request to the one mirror nearest to us; when that one is down, the
# project's own server has the same two packages. The repositories they set up know all mirrors.
set -euo pipefail
fedora="$(rpm -E %fedora)"
release_packages() {
    dnf -y install \
        "https://$1/free/fedora/rpmfusion-free-release-${fedora}.noarch.rpm" \
        "https://$1/nonfree/fedora/rpmfusion-nonfree-release-${fedora}.noarch.rpm"
}
release_packages mirrors.rpmfusion.org || release_packages download1.rpmfusion.org
