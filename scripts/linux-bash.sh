#!/bin/bash
# The Linux side of lib-bash.ps1's Invoke-LinuxBash (RUY-1968): the Fedora 44 WSL distribution in which the host
# scripts run scripts/test-vm-checks.sh.
#   linux-bash.sh setup <user>   one-time, as root (the command is lib-bash.ps1's Get-LinuxBashSetupCommand, which
#                                every "missing" FAIL line prints): creates <user> and installs the packages below
#   linux-bash.sh check          before every run, as that user: exit 3 with one `missing <command> (<package>)` line
#                                per command that is not there; while an image or disk build runs in WSL it waits,
#                                with a note every 5 minutes, and gives up (exit 4) after 90 minutes
#   linux-bash.sh builds         prints the image and disk builds that run in WSL, exit 0 when there is one
#                                (free-space-wsl.sh asks the same)
# The list is what the fixtures need beyond a minimal fedora:44 container, found by running them there as a non-root
# user until the case list equalled CI's (RUY-1968: python3 and cmp), plus pgrep for `builds`; each entry is a command
# and the package that has it.
set -u
needs=(
    python3:python3
    cmp:diffutils
    pgrep:procps-ng
)

builds() { pgrep -fa 'podman build|bootc-image-builder|make-disk'; }

case "${1:-}" in
    setup)
        user="${2:?usage: linux-bash.sh setup <user>}"
        [ "$(id -u)" = 0 ] || { echo "run it as root: wsl -d <distro> -u root bash $0 setup $user"; exit 1; }
        id "$user" >/dev/null 2>&1 || useradd -m "$user" || exit 1
        dnf -y install "${needs[@]#*:}" || exit 1
        echo "ok: user $user, packages ${needs[*]#*:}"
        ;;
    check)
        miss=0
        for n in "${needs[@]}"; do
            command -v "${n%%:*}" >/dev/null 2>&1 || { echo "missing ${n%%:*} (${n#*:})"; miss=1; }
        done
        [ "$miss" = 0 ] || exit 3
        began=$SECONDS; note=0
        while running="$(builds)"; do
            waited=$(( (SECONDS - began) / 60 ))
            if [ "$waited" -ge 90 ]; then echo "an image or disk build still runs in WSL after 90 min: $running"; exit 4; fi
            if [ $((SECONDS - began)) -ge "$note" ]; then
                echo "    waiting for the image or disk build in WSL to end (waited $waited min): $(head -1 <<< "$running")"
                note=$((note + 300))
            fi
            sleep 30
        done
        ;;
    builds) builds ;;
    *) echo "usage: linux-bash.sh setup <user> | check | builds"; exit 2 ;;
esac
