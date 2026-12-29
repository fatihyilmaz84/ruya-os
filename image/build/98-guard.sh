#!/usr/bin/env bash
# Regrowth guard (T-195): the build fails when a package the image must not carry is installed,
# a unit nobody has a reason for is enabled, or a developer tool of ours is in it. Prints the package count and /usr size at the end.
# Why each pattern is banned: docs/image-packages.md.
#
# Each list it judges is assigned on a line of its own: a command that fails there stops the build. Inside `if`, `[ ]`
# or `< <(...)` its failure would read as an empty list, "nothing wrong" (RUY-2460).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"

# Banned package name globs. Exceptions are exact names, below.
banned=(
    'gnome-*' 'kde-*' 'plasma-*' 'xfce*' 'lxqt-*' 'mate-*' 'cinnamon*' gdm sddm lightdm
    cups 'cups-client*' 'cups-filters*' 'cups-browsed' 'sane-*' hplip
    firewalld 'cockpit*'
    'qemu-user*'
    'sssd*' 'samba' 'samba-*' realmd adcli 'clevis*'
    nfs-utils rpcbind avahi toolbox lvm2 dmraid
    'python3-botocore' 'python3-boto3' 'python3-s3transfer'
    kdump-utils 'xorg-x11-server*'
    sudo
)
# Allowed although they match: ffmpeg's libavformat links libsmbclient, which needs these.
# (samba-client-libs etc. cannot go without removing ffmpeg and Qt Multimedia, see 50-slim.sh.)
# xorg-x11-server-Xwayland: the rootless X server for X11-only apps, one per app instance and
# only while that app runs (ADR-034); it is no display server of its own (Xorg stays banned).
exceptions=(samba-client-libs samba-common samba-core-libs samba-ndr-libs xorg-x11-server-Xwayland)

found=0
packages="$(rpm -qa --qf '%{NAME}\n' | sort -u)"
while read -r name; do
    for pat in "${banned[@]}"; do
        # shellcheck disable=SC2053
        if [[ "$name" == $pat ]]; then
            skip=0
            for e in "${exceptions[@]}"; do [ "$name" = "$e" ] && skip=1; done
            if [ "$skip" = 0 ]; then
                echo "98-guard: banned package installed: $name (pattern $pat)"
                found=1
            fi
        fi
    done
done <<<"$packages"

# Enabled units must be in enabled-units.txt.
allowed="$(sed -E 's/#.*//; s/^[[:space:]]+//' "$here/enabled-units.txt" | awk 'NF {print $1}' | sort -u)"
for scope in "" "--global"; do
    enabled="$(systemctl $scope list-unit-files --state=enabled --no-legend)"
    while read -r unit _; do
        [ -n "$unit" ] || continue
        if ! grep -qxF "$unit" <<<"$allowed"; then
            echo "98-guard: enabled unit without a reason: $unit ${scope:+(user)} (add it to image/build/enabled-units.txt with a reason, or disable it in system-preset/45-ruyaos.preset)"
            found=1
        fi
    done <<<"$enabled"
done

# Setuid/setgid helpers the console must not carry (RUY-18, 01-platform.md section 3): sudo is
# removed (50-slim.sh), pkexec and pam_timestamp_check lose their bit in the Containerfile.
for f in /usr/bin/sudo /usr/bin/pkexec /usr/bin/pam_timestamp_check /usr/sbin/pam_timestamp_check; do
    [ -e "$f" ] || continue
    setuid="$(find "$f" -maxdepth 0 -perm /6000)"
    if [ -n "$setuid" ]; then
        echo "98-guard: setuid/setgid helper in the image: $f"
        found=1
    fi
done

# Our developer tools (ADR-072: never part of the image). The mock takes a caller's word for who it is.
tools="$(find / -xdev \( -name 'ruya-platform-mock*' -o -name 'ruya-platform-conformance*' -o -name 'ruya-pack' \) -print)"
if [ -n "$tools" ]; then
    echo "98-guard: developer tools in the image: $tools"
    found=1
fi

# Dangling enablement links (a removed package's unit).
dangling="$(find /etc/systemd/system -xtype l -print)"
if [ -n "$dangling" ]; then
    echo "98-guard: dangling links in /etc/systemd/system:"
    echo "$dangling"
    found=1
fi

echo "98-guard: $(rpm -qa | wc -l) packages, /usr $(du -sx --block-size=1M /usr | cut -f1) MiB"
[ "$found" = 0 ] || { echo "98-guard: FAILED"; exit 1; }
echo "98-guard: ok"
