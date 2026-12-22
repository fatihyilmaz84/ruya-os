#!/bin/bash
# The Linux side of lib-bash.ps1's Invoke-LinuxBash (RUY-1968): the Fedora 44 WSL distribution in which the host
# scripts run scripts/test-vm-checks.sh.
#   linux-bash.sh setup <user>   one-time, as root (the command is lib-bash.ps1's Get-LinuxBashSetupCommand, which
#                                every "missing" FAIL line prints): creates <user> and installs the packages below
#   linux-bash.sh check [wait]   before every run, as that user: exit 3 with one `missing <command> (<package>)` line
#                                per command that is not there. With `wait` (the first call of a run, lib-bash.ps1's
#                                Wait-LinuxBashBuilds) it waits while an image or disk build runs in WSL, with a note
#                                every 5 minutes, and gives up (exit 4) after 90 minutes; without it (the run already
#                                waited once) it says that a build runs and that the run goes on beside it
#   linux-bash.sh builds         prints the image and disk builds that run in WSL, exit 0 when there is one
#                                (free-space-wsl.sh asks the same)
#   linux-bash.sh state          one line that changes when what the fixtures run on does: the user, and the number and
#                                a hash of the installed packages (Get-LinuxBashState, RUY-1998)
#   linux-bash.sh matches <line> exit 0 when <line>, a process's command line, is such a build (test-vm-checks.sh's
#                                linux-bash section proves the pattern on real and fake command lines)
# The list is what the fixtures need beyond a minimal fedora:44 container, found by running them there as a non-root
# user until the case list equalled CI's (RUY-1968: python3 and cmp), plus pgrep for `builds` and setsid for test-vm-checks.sh's runner (with pgrep's pkill); each entry is a command
# and the package that has it.
set -u
needs=(
    python3:python3
    cmp:diffutils
    pgrep:procps-ng
    setsid:util-linux-core
)

# A real build is a process whose command line STARTS with podman build (build.sh, lib-flatpak-repo.sh; also through sudo
# or by full path) or with bash running image-chain.sh, build.sh or make-disk.sh (so the steps between two podman calls
# count too), or make-disk's bootc-image-builder container. Anchored, because a script named podman (the fixtures'
# fake in test-vm-checks.sh's lib-flatpak-repo case) runs as `/bin/sh .../bin/podman build`, and a grep that reads
# build.sh names it in its arguments: neither is a build (the unanchored pattern made another worktree's preflight
# wait while the fixtures ran, RUY-1968 review). The container is `podman run ... bootc-image-builder:<tag>` outside and
# bootc-image-builder inside: with that name unanchored, two preflights at once took each other's pgrep for a build.
build_pattern='^(sudo )?([^ ]*/)?(podman build|podman run .*/bootc-image-builder|bootc-image-builder|bash ([^ ]*/)?(image-chain|build|make-disk)\.sh)([ :]|$)'
builds() { pgrep -fa "$build_pattern"; }
cap_min=90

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
        if [ "${2:-}" != wait ]; then
            if running="$(builds)"; then
                echo "    an image or disk build runs in WSL; this run waited for builds once already, so it runs beside it: $(head -1 <<< "$running")"
            fi
            exit 0
        fi
        began=$SECONDS; note=0
        while running="$(builds)"; do
            waited=$(( (SECONDS - began) / 60 ))
            if [ "$waited" -ge "$cap_min" ]; then echo "an image or disk build still runs in WSL after $cap_min min: $(head -1 <<< "$running")"; exit 4; fi
            if [ $((SECONDS - began)) -ge "$note" ]; then
                echo "    waiting for the image or disk build in WSL to end (waited $waited min): $(head -1 <<< "$running")"
                note=$((note + 300))
            fi
            sleep 30
        done
        ;;
    builds) builds ;;
    state)
        packages="$(rpm -qa)" && [ -n "$packages" ] || { echo "rpm -qa failed"; exit 1; }
        packages="$(LC_ALL=C sort <<< "$packages")"
        echo "linux state: user $(id -un), $(wc -l <<< "$packages") packages $(sha256sum <<< "$packages" | cut -d' ' -f1)"
        ;;
    matches) grep -Eq "$build_pattern" <<< "${2:?usage: linux-bash.sh matches <command line>}" ;;
    *) echo "usage: linux-bash.sh setup <user> | check [wait] | builds | state | matches <command line>"; exit 2 ;;
esac
