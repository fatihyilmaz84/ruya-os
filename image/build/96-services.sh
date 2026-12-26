#!/usr/bin/env bash
# Services that stay installed but are not wanted (T-195). Runs after image/rootfs is copied, so
# the preset file in /usr/lib/systemd/system-preset/45-ruyaos.preset exists. The preset file says
# what is disabled; `systemctl preset` removes the enablement links Fedora's packages made.
set -euo pipefail
preset=/usr/lib/systemd/system-preset/45-ruyaos.preset
test -f "$preset"

while read -r verb unit; do
    [ "$verb" = disable ] || continue
    if systemctl cat "$unit" >/dev/null 2>&1; then
        systemctl preset "$unit"
        if systemctl is-enabled --quiet "$unit" 2>/dev/null; then
            echo "96-services: $unit is still enabled after preset"
            exit 1
        fi
    else
        echo "96-services: $unit does not exist (package removed): skipped"
    fi
done <"$preset"

# Fedora's OCI remote is not wanted: ruya-flathub-remote.service adds Flathub and deletes `fedora`
# (03 §6). The stock unit would add `fedora` again on the first boot.
# Ctrl+Alt+Del reaches systemd from any keyboard while no compositor holds the VT, and would restart the
# console (RUY-2321, 01 §3 rule 19; the burst rule is off in system.conf.d/60-ruyaos-ctrl-alt-del.conf).
# --force: Fedora ships an /etc link of ctrl-alt-del.target to reboot.target, which a plain mask refuses to replace.
MASKED="flatpak-add-fedora-repos.service ctrl-alt-del.target"
for unit in $MASKED; do
    systemctl mask --force "$unit"
done
