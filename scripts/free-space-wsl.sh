#!/bin/bash
# The WSL half of scripts/free-space.ps1 (run that, not this): runs as root in the distribution.
# Exit 3 while an image or disk build, or a run of the VM-check fixtures (RUY-1968), is still running.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

if running="$(bash "$here/linux-bash.sh" builds)"; then
    echo "An image or disk build is still running in WSL; try again when it ends:"
    echo "$running"
    exit 3
fi
# Invoke-LinuxBash (lib-bash.ps1) runs them here; the shutdown after this script would kill one halfway.
if running="$(pgrep -fa 'test-vm-checks\.sh')"; then
    echo "The VM-check fixtures (test-vm-checks.sh) are running in WSL; try again when they end:"
    echo "$running"
    exit 3
fi

podman rm -f registry >/dev/null 2>&1 || true
podman container prune -f >/dev/null
podman images --format '{{.Repository}}:{{.Tag}}' | grep '^localhost:5000/' | xargs -r podman rmi -f >/dev/null
# build.sh tags every Containerfile stage as localhost/ruyaos-cache:<stage> (RUY-771), so the build
# cache is not dangling and a plain prune keeps it; stale untagged images go.
podman image prune -f >/dev/null
# A crashed build leaves its working folders and anonymous volumes behind (RUY-957).
rm -rf /var/tmp/buildah[0-9]* 2>/dev/null || true
# ... and its build containers, which only `--external` lists and `podman container prune` never
# removes: 83 of them since 2026-11-03 held 37 GB (lead-45). No build runs here (checked above).
ext="$(podman ps -a --external -q | wc -l)"
podman ps -a --external -q | xargs -r podman rm -f >/dev/null 2>&1 || true
echo "  removed build containers: $ext -> $(podman ps -a --external -q | wc -l)"
podman volume prune -f >/dev/null 2>&1 || true
podman images --format '  kept {{.Repository}}:{{.Tag}} {{.Size}}'
fstrim -a >/dev/null 2>&1 || true
echo "  WSL in use: $(df -h --output=used / | tail -1 | tr -d ' ')"
