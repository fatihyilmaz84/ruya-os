# What is in the RuyaOS image, and why

Written in T-195 (owner, 2026-11-06: minimise the image; printing is not needed). The package table in
[`01-platform.md`](specs/01-platform.md) §1.2 is the design intent; **this file is what the built image
holds**. Rule: every package that is a leaf in the image (`dnf leaves`: nothing else depends on it) has a row
here, and every enabled unit has a reason. `scripts/check-image-manifest.sh` (in WSL, after a build) fails
for a leaf that is not named in backticks in this file; `image/build/98-guard.sh` fails the build for a banned
package or an enabled unit outside `image/build/enabled-units.txt`.

Size, measured with `rpm -qa` and `du -sx /usr` in the image:

| Image | Packages | `/usr` |
|---|---|---|
| 0.0.45-fw (before) | 894 | 4.15 GiB |
| 0.0.46-t195 (after) | 793 | 3.79 GiB |

`/usr` is 365 MiB smaller. The image as a container (4.99 GB) is not: the removal is a layer of its own on top of the base image, which still carries the deleted files, so an update still downloads them (rechunking the image would fix that; Inbox). The deployed system does not have them.

The rest is mostly what ADR-009 requires: the NVIDIA user space (1.0 GB), firmware (300 MB), Mesa and LLVM
(400 MB), Qt, codecs.

## 1. Leaf packages

`fedora-bootc` is the base: its packages are the bootc/ostree/systemd/SELinux/SSH/kernel group below. Groups
are in the order of the spec: UI, services, gaming and media, drivers and firmware, base and bootc.

### UI (the shell)

| Leaf | Why |
|---|---|
| `qt6-qtwayland` | `ruya-shell` is the Wayland compositor (QtWaylandCompositor, ADR-002 A) and runs on KMS through eglfs |
| `qt6-qtmultimedia` | video and sound cues in the shell. It pulls `qt6-qtbase`, `qt6-qtdeclarative`, `qt6-qtquick3d` and `qt6-qtshadertools`; `qt6-qtbase-gui` pulls `gtk3` (the GTK platform theme) and `cups-libs` (Qt's print support, no daemon): they stay because Qt requires them |
| `qt6-qtimageformats` | the WebP image plugin (`libqwebp.so`): `ruya-play-art` re-encodes .play art as WebP (05), and without the plugin the shell shows no card art (`Unsupported image format`, RUY-1014). It also carries the TIFF, MNG and TGA plugins, which the shell does not use; its libraries (`libwebp`, `libtiff`, `libmng`, `jasper-libs`) are small and none matches `98-guard.sh` (installed by `20-base.sh`) |
| `google-noto-sans-fonts` | fonts for the shell and for text in languages the shell's own font lacks (installed by `20-base.sh`) |
| `plymouth-theme-spinner` | boot splash (`plymouth` itself is in the base); the stock theme, kept as a fallback (`plymouth-set-default-theme spinner`) |
| `plymouth-plugin-script` | the `script` module of Plymouth, which draws the RuyaOS theme (T-269): the `two-step` module of the stock theme cannot scale its images to the screen height (about 25 KB) |
| `kmscon` | the base image's text console on tty2 and up; support only, `ruya-compositor@tty1` owns tty1 |
| `ncurses`, `man-db`, `vim-minimal` | the support shell (`clear`, `man`, `vi`), over SSH or tty2 |

### X11-only apps (ADR-034, RUY-434)

| Leaf | Why |
|---|---|
| `xorg-x11-server-Xwayland` | the rootless X server for apps that have no Wayland support (ADR-034): one per app instance, inside the app's unit, only while that app runs; nothing starts it at boot. It matches the banned `xorg-x11-server*` pattern, so `98-guard.sh` allows **exactly this name** (Xorg itself stays banned). It is not setuid and runs as SELinux `xserver_t` |
| `xcb-util-cursor` | `libxcb-cursor`, which `xwayland-satellite` links. Qt (`qt6-qtbase-gui`) already pulls it in; `20-base.sh` names it so the satellite does not depend on that |
| `open-sans-fonts` | the font `xwayland-satellite` asks for (`font(opensans)` in Fedora's package) |

With their dependencies (`libXdmcp`, `libXfont2`, `libei`, `liboeffis`, `libfontenc`, `libxcvt`, `libxkbfile`,
`xkbcomp`) this adds 10 packages; with the satellite binary (4.8 MB) `/usr` grows by 10 MiB (0.0.72: 795 packages,
3987 MiB; 0.0.72-ruy434: 805 packages, 3997 MiB). None of the dependencies matches a banned pattern (the guard checks
every build).

`xwayland-satellite` itself is **not** a Fedora package in the image: see "Built from source with our patches" below.

### Services (what the Rust services and the shell call)

| Leaf | Why |
|---|---|
| `NetworkManager-wifi` | `ruya-devices` Network; Wi-Fi. `NetworkManager` itself comes with the base |
| `NetworkManager-tui` | `nmtui` for support on a console without the shell |
| `bluez` | `ruya-devices` Bluetooth (`bluetooth.service`, `bluetoothctl`, `btmon` for debugging on the Dell) |
| `upower`, `upower-libs` | controller batteries (`ruya-devices`) |
| `pipewire-pulseaudio`, `pipewire-alsa`, `pipewire-utils` | audio: PulseAudio and ALSA clients through PipeWire; `pw-dump` is what `ruya-devices` reads. `pipewire` and `wireplumber` come with them. **Never** `pulseaudio` or `jack` (conflict) |
| `fedora-flathub-remote` | the signed Flathub `.flatpakrepo`, used by `ruya-flathub-remote.service`. It pulls `flatpak`, which `ruya-store`, `ruya-library` and `ruya-session` run (`flatpak-libs`, listed beside it, is libflatpak: `ruya-store` runs its transactions through it, RUY-28; Fedora's CLI does not link it); `bubblewrap` and `xdg-dbus-proxy` come with it (sandbox) |
| `greenboot-default-health-checks` | `greenboot`, the automatic rollback (`greenboot-healthcheck.service`) |
| `chrony` | the clock: TLS, update checks, the scheduled night restart |
| `cloud-utils-growpart` | `bootc-generic-growpart` grows the root partition of a disk image on first boot |

`udisks2` (USB storage, `ruya-devices`), `polkit`, `dbus-broker`, `python3` and `skopeo`/`podman` are not
leaves: other packages depend on them (`udisks2` through `libblockdev-*`, `skopeo` and `podman` through `bootc`,
`greenboot` and `rpm-ostree`; `python3` through `python3-libdnf5`). `vm-*-check.sh` need
`python3` and `pkaction`/`pkcheck` in the guest.

`ruya-play` (RUY-829) calls `flatpak` (`build-finish`, `build-export`, `install`, `remote-add`), `ostree`
(`init`) and `gpg` (its device key; `gnupg2` comes with the base through `gpgme`) and `systemd-run` (its helper
unit): no package of its own.

### Gaming and media (codecs, GPU video, controllers)

| Leaf | Why |
|---|---|
| `ffmpeg` | full codec set from RPM Fusion (ADR-009); Qt Multimedia uses it. It links `libsmbclient`, so `samba-client-libs`, `samba-common`, `samba-core-libs`, `samba-ndr-libs`, `libwbclient`, `libldb` stay |
| `gstreamer1-plugin-libav`, `gstreamer1-plugins-bad-freeworld`, `gstreamer1-plugins-ugly`, `gstreamer1-plugin-openh264` | GStreamer plugin set for host-side consumers (ADR-009) |
| `mesa-va-drivers-freeworld` | VA-API H.264/HEVC/VC1 on AMD and virtio |
| `intel-media-driver`, `libva-intel-driver` | VA-API on Intel (iHD for Gen8+, i965 for older): the Dell's UHD |
| `libva-nvidia-driver` | VA-API on NVIDIA through NVDEC |
| `libva-utils` | `vainfo`, for support |
| `libdvdnav`, `librabbitmq`, `librist`, `xevd-libs`, `xeve-libs` | libraries of the codec set (`ffmpeg` / GStreamer plugins) that nothing else names |
| `rpmfusion-free-release`, `rpmfusion-nonfree-release` | the repositories for the codecs and the NVIDIA driver (also for updates inside a derived image) |

Mesa (`mesa-dri-drivers`, `mesa-vulkan-drivers`, 240 MB, plus `llvm-libs`, 147 MB) is required by Qt and needed by every GPU
that is not NVIDIA, and by the VM (software rendering).

Gaming kernel settings are rootfs files, not packages (`01` §1.5): `image/rootfs/usr/lib/modules-load.d/ruyaos-ntsync.conf` loads
the `ntsync` module that the `kernel` package ships (RUY-525: `/dev/ntsync` for Proton), and
`image/rootfs/usr/lib/sysctl.d/60-ruyaos-gaming.conf` sets `vm.max_map_count` and `kernel.split_lock_mitigate` as SteamOS does
(RUY-527). `image/rootfs/usr/lib/modules-load.d/ruyaos-input.conf` loads the `kernel` package's `uhid`, `hid_playstation` and
`hid_nintendo` for the pads that match the player's controller (RUY-2301, `06` §3).

### Drivers and firmware (ADR-009: all of it stays)

| Leaf | Why |
|---|---|
| `kernel-modules-extra` | `xpad.ko` (wired Xbox 360/One pads and the Xbox 360 wireless receiver, RUY-154) lives only here in Fedora; installed in `40-nvidia.sh` at the kernel's version. It carries many other rarely used modules that load only for hardware that is plugged in |
| `kernel`, `kmod-nvidia` | the kernel, and the NVIDIA module built for it in `40-nvidia.sh` (signed with an ephemeral key; the public cert is in `/usr/share/ruyaos/secureboot`) |
| `xorg-x11-drv-nvidia` | NVIDIA user space: EGL/GL/Vulkan, **NVDEC/NVENC** (`libnvcuvid`, `libnvidia-encode`, inside `xorg-x11-drv-nvidia-cuda-libs`, 487 MB, which `libva-nvidia-driver` needs), suspend helpers. Not trimmed: it is one package set from RPM Fusion, and the `nvidia-settings` GUI is a hard dependency of it |
| `xorg-x11-drv-nvidia-power` | NVIDIA suspend/resume/hibernate units (`nvidia-suspend.service` etc.) |
| `nvidia-settings` | required by `xorg-x11-drv-nvidia`; 4.5 MB |
| `iwlwifi-dvm-firmware`, `iwlwifi-mvm-firmware`, `iwlegacy-firmware` | Intel Wi-Fi (the Dell); added by T-162; `20-base.sh` also installs `iwlwifi-mld-firmware` and `iwlbluetooth-firmware` |
| `mediatek-firmware`, `libertas-firmware`, `atmel-firmware`, `zd1211-firmware` | Wi-Fi and Bluetooth of other vendors (T-162) |
| `alsa-sof-firmware`, `alsa-firmware`, `alsa-tools-firmware` | sound chips (Sound Open Firmware, T-162) |
| `intel-vsc-firmware` | Intel Visual Sensing Controller (laptops) |
| `microcode_ctl` | CPU microcode |
| `exfatprogs`, `ntfs-3g` | installed on purpose by `20-base.sh`: `ruya-devices` formats/mounts exFAT and NTFS sticks (weakly required, so `dnf leaves` does not list them) |
| `nvme-cli`, `sg3_utils` | disk tools for support and `udisks2`'s SMART/NVMe plugins |
| `ethtool`, `net-tools`, `iproute-tc`, `iptables-utils`, `bind-utils` | network debugging |
| `fwupd`, `fwupd-plugin-modem-manager`, `fwupd-plugin-uefi-capsule-data` | firmware updates from the LVFS (UEFI capsules; no shell UI yet). Not enabled, D-Bus activated |
| `zram-generator` | compressed swap in RAM; configured by `image/rootfs/usr/lib/systemd/zram-generator.conf` (T-465, `01` §1.4); `zram-generator-defaults` is deliberately not installed |
| `efibootmgr`, `shim-x64`, `grub2-pc` | boot loader tools (`bootupd`, UEFI and BIOS installs) |

### Base and bootc

| Leaf | Why |
|---|---|
| `dnf5`, `python3-libdnf5`, `python3-rpm` | the package manager of the base image (derived images are built with it; `rpm` needs the bindings) |
| `dracut-network`, `dracut-squash` | initramfs modules the bootc base asks for |
| `cryptsetup` | LUKS tools (`udisks2` opens encrypted USB drives; the initramfs `crypt` module) |
| `openssh-server`, `openssh-clients` | SSH: support, the dev loop and the VM checks |
| `openssl` | certificates and TLS tools for support |
| `nss-altfiles` | users and groups in `/usr/lib` (ostree) |
| `console-login-helper-messages-issuegen`, `console-login-helper-messages-profile` | login banner of the base image |
| `acl`, `attr`, `bzip2`, `hostname`, `keyutils`, `lsof`, `socat`, `gawk-all-langpacks` | small base tools that scripts and support use |

## 2. Removed from the base image (`image/build/50-slim.sh`)

Measured on 0.0.45-fw: 100 requested packages, 101 with the one dependent (`lvm2-libs`); 894 → 793 packages.

| Group | Packages | Why |
|---|---|---|
| CPU emulators | `qemu-user-static*` (18 packages, 171 MB) | nothing runs foreign binaries |
| Cloud SDK | `python3-botocore`, `python3-boto3`, `python3-s3transfer`, `python3-jmespath`, `python3-dateutil` (123 MB), `sos`, `python3-pexpect`, `python3-ptyprocess`, `python3-requests`, `python3-pysocks`, `python3-urllib3`, `python3-idna`, `python3-charset-normalizer`, `python3-html2text`, `python3-pyyaml`, `python3-six`, `python3-packaging`, `python3-file-magic` | boto and the python libraries only `sos` and the cloud tools used; the services are Rust |
| Enterprise identity | `sssd*`, `adcli`, `gssproxy`, `clevis*`, `libsss_*`, `libipa_hbac`, `libini_config`, `libcollection`, `libdhash`, `libpath_utils`, `libref_array`, `libbasicobjects`, `cyrus-sasl-gssapi`, `jose`, `libjose`, `luksmeta`, `libluksmeta`, `libverto-libev`, `libev`, `c-ares`, `adcli-selinux` | profiles are plain Unix users from `useradd`; `authselect` is on the `local` profile (no `pam_sss`); no network-bound disk unlock |
| Cloud agents | `NetworkManager-cloud-setup`, `WALinuxAgent-udev` | Azure/EC2 metadata |
| NFS | `nfs-utils`, `nfs-client-utils`, `nfsv3-client-utils`, `nfsv4-client-utils`, `nfs-common-utils`, `libnfsidmap`, `rpcbind`, `quota`, `quota-nls` | no network file systems |
| LVM | `lvm2`, `device-mapper-persistent-data`, `device-mapper-event`, `device-mapper-event-libs`, `libaio`, and `lvm2-libs` (dependent) | the root is a plain xfs partition. `mdadm` stays: `udisks2` requires `libblockdev-mdraid`. The initramfs omits the `lvm` and `clevis` modules (`60-ruyaos-slim.conf`) |
| Daemons and tools | `avahi`, `libdaemon`, `toolbox`, `stalld`, `irqbalance`, `iptables-services` | mDNS, toolbox containers, realtime stall detector, IRQ balancing, iptables-save restore (NetworkManager uses nftables) |
| Setuid helpers (RUY-18) | `sudo`, `sudo-python-plugin` | nobody logs in to elevate: the services are root units and support reaches the console as root over SSH. `pkexec` (polkit) and `pam_timestamp_check` (pam) stay installed without their setuid bit (Containerfile); `98-guard.sh` bans `sudo` and fails on either bit |
| Crash dumps and build tools | `kdump-utils`, `kexec-tools`, `makedumpfile`, `chunkah`, `fedora-repos-archive` | `kdump` is not set up on a console; the others are for building images |

Considered and **kept**, with the reason:

| Package | Why it stays |
|---|---|
| `libsmbclient`, `samba-client-libs`, `samba-common`, `samba-core-libs`, `samba-ndr-libs`, `libwbclient`, `libldb`, `krb5-libs` | `ffmpeg` (libavformat) links `libsmbclient`: removing it removes `ffmpeg` and `qt6-qtmultimedia`. The banned-package guard allows exactly the four `samba-*` libraries |
| `gtk3`, `cups-libs`, `cups-filesystem` | `qt6-qtbase-gui` requires them (GTK platform theme, Qt print support). There is no print daemon, no `sane` and no `hplip`: printing is not supported |
| `podman`, `skopeo`, `criu` | `bootc`, `greenboot` and `rpm-ostree` require `podman` (`skopeo` is how `bootc` pulls an image); `podman` recommends `criu` |
| `accountsservice`, `appstream`, `glycin-*` | `flatpak` requires them. The unit `accounts-daemon.service` is disabled |
| `mdadm`, `libblockdev-mdraid` | `udisks2` requires `libblockdev-mdraid`, which requires `mdadm` |
| `tpm2-tools` | the bootc dracut config adds the `tpm2-tss` module, which needs it (dracut stops without it) |
| `qt6-qtquick3d`, `qt6-qtshadertools`, `assimp` | `qt6-qtmultimedia` requires them |
| `fwupd` | firmware updates for real hardware (see above); not enabled |
| `xorg-x11-drv-nvidia*`, `kmod-nvidia`, `nvidia-gpu-firmware`, `linux-firmware` and the vendor firmware packages | ADR-009; nothing in the NVIDIA set is optional (see the table above) |

## 3. Enabled units

`systemctl list-unit-files --state=enabled` (system) and `systemctl --global ...` (user) hold only the units in
`image/build/enabled-units.txt`, each with its reason; `98-guard.sh` fails the build for any other. Disabled
(`image/rootfs/usr/lib/systemd/system-preset/45-ruyaos.preset`, applied by `96-services.sh`; the packages stay
where something requires them) or removed with their package:

| Unit | Result | Why |
|---|---|---|
| `sssd.service`, `avahi-daemon.service`/`.socket`, `lvm2-monitor.service`, `lvm-devices-import.path`/`.service`, `dm-event.socket`, `lvm2-lvmpolld.socket`, `clevis-luks-askpass.path`, `nfs-client.target`, `irqbalance.service` | removed with their packages | |
| `accounts-daemon.service` | disabled | `flatpak` requires `accountsservice`; nothing here asks for user accounts over D-Bus |
| `systemd-homed.service`, `systemd-homed-activate.service` | disabled | profiles are plain Unix users (ADR in `00-overview.md`: not systemd-homed) |
| `mdmonitor.service`, `raid-check.timer` | disabled | no software RAID; `mdadm` stays only for `udisks2` |
| `authselect-apply-changes.service`, `fips-crypto-policy-overlay.service` | disabled | the PAM profile is fixed (`local`); FIPS mode is not supported |
| `rpm-ostree-countme.timer` | disabled | Fedora's usage counter makes a network call; not wanted |
| `bootc-fetch-apply-updates.timer` | disabled | it runs `bootc upgrade --apply` (a reboot) on its own schedule; `ruya-update` owns the update policy (check, download, announce, restart at night when idle) |
| `flatpak-add-fedora-repos.service` | masked | `ruya-flathub-remote.service` adds Flathub and deletes the `fedora` remote; this stock unit would add it back (T-140 documented it as masked; it was not) |

## Built from source with our patches

Two components are rebuilt in their own `image/Containerfile` stage from the Fedora source RPM of the version
Fedora ships at build time, with a patch of ours; only the result is copied into the image, never the RPM.

| Component | Stage | Patches | Built against (in the image) |
|---|---|---|---|
| Qt's linux-dmabuf compositor plugin (T-358) | `qt-dmabuf` | `image/qt/0001-linux-dmabuf-v4-feedback.patch` | `/usr/share/ruyaos/qt-dmabuf-built-against`; it uses private Qt API, so the build fails when the image's Qt differs |
| `/usr/bin/xwayland-satellite` (RUY-434, ADR-034) | `xwayland-satellite` | `image/patches/xwayland-satellite/0001-accept-xdg-wm-base-v1.patch`, `0002-name-wl-output-without-name-event.patch` | `/usr/share/ruyaos/xwayland-satellite-built-against` |

**xwayland-satellite.** The X window manager for X11-only apps (ADR-034): it runs Xwayland and shows each X window
as an xdg toplevel on the profile's Wayland socket. Fedora's build (0.8.3) panics against `ruya-shell`, because
QtWaylandCompositor offers `xdg_wm_base` version 1 and `wl_output` version 2 (both hard-coded in qtwayland; RUY-1):

- `0001` binds `xdg_wm_base` at the offered version from 1 to 6 (upstream asks for 2..=6);
- `0002` names an output that has no `name` event (`wl_output` < 4) `WL-<n>` instead of unwrapping the missing name.

The stage builds Fedora's spec with `rpmbuild` and the crates Fedora vendors in its source RPM (no network fetch
of crates or GitHub sources), the patches added to the spec and applied with fuzz 0, then ships the stripped
binary and `/usr/share/licenses/xwayland-satellite/` (`LICENSE`, MPL-2.0, plus Fedora's list of the vendored
crates' licences). Fedora's `xwayland-satellite` RPM and its user unit are not installed; nothing starts the
satellite at boot (`ruya-session` starts one per X11 app instance, RUY-435).

**When a patch fails** (a Fedora update to the satellite changed the lines it touches, so the stage stops with a
rejected hunk): rebase the patch on the new source (inspect it with `dnf download --source xwayland-satellite`
in a throw-away Fedora container) and keep its header up to date, or drop it when upstream or Qt has caught up.
`0001` is harmless and can go once qtwayland offers `xdg_wm_base` >= 2; `0002` can go once qtwayland offers
`wl_output` >= 4 or upstream stops unwrapping the name. Both patches are to be offered upstream (owner, 2026-11-13;
the lead files the PR); status: not yet filed.

**Licence.** xwayland-satellite is MPL-2.0. The MPL makes the source of modified files available under the
same licence: the repository carries the patches (and their source is Fedora's public source RPM), which
covers the two modified files; the licence text ships in the image.

## The Play platform: the launcher and the system runners (not packages)

ADR-038 (RUY-34): the `.play` launcher and the image's system runners are files on `/usr/lib/ruyaos/play/`, which
`tmpfiles.d/ruya-play-platform.conf` shows to Flatpak as unmaintained extensions. They update with the OS; there is no
other channel for them. `scripts/check-image-manifest.sh` fails when the launcher or a runner folder of the image has no
row here.

| In the image | What | From | Size |
|---|---|---|---|
| `ruya-play-launch` (`/usr/lib/ruyaos/play/launcher/bin/`) | the launcher every `.play` app runs (`org.ruyaos.Play.Launcher//1`), static (glibc `crt-static`, static-pie; `glibc-static` in the build stage only) | `services/ruya-play-launch`, the `services-build` stage (Fedora's `rust-std-static-x86_64-unknown-linux-musl`, `musl-gcc`, `musl-libc-static`; build stage only) | a few MB |
| `ProtonGE11` (`/usr/lib/ruyaos/play/runners/ProtonGE11/`) | GE-Proton11-13, the default Windows runner (ADR-025; `org.ruyaos.Play.Runner.ProtonGE11//1`, family `proton-ge`) | the upstream release tarball pinned in `image/play/runners/ProtonGE11/pin` (SHA-256 `2761e8ef...ff22`), unpacked by `image/play/install-runners.sh`, plus our `runner.json` | **1567 MiB** unpacked (6194 files, 1965 links, 894 folders; measured from the tarball's listing, RUY-34, re-measured RUY-1100); the tarball is 571 MiB |
| `Wine11` (`/usr/lib/ruyaos/play/runners/Wine11/`) | plain Wine stable 11.0 (`wine-11.0`, vanilla, not staging), the second Windows runner (ADR-025 as narrowed by RUY-915; `org.ruyaos.Play.Runner.Wine11//1`, family `wine`); the WoW64 build, which runs 32-bit Windows programs without 32-bit Linux libraries; no wine-mono or wine-gecko (a game that needs one bundles it) | the Kron4ek/Wine-Builds release `wine-11.0-amd64-wow64.tar.xz` pinned in `image/play/runners/Wine11/pin` (SHA-256 `39574efa...0314`, as GitHub lists it), unpacked by `image/play/install-runners.sh` (the `play-runners` stage installs `xz` for it), plus our `runner.json` | **684 MiB** unpacked (3979 files, 16 links, 27 folders; measured from the tarball's listing, RUY-37); the tarball is 70 MiB |

**Size.** The runner trees are the largest single addition to the image so far: the deployed `/usr` grows by about
2.2 GiB (GE-Proton 1.5 GiB, Wine stable 0.7 GiB) and the image as a container by about the tarballs' compressed size
(611 MiB). They are a layer of their own (the `play-runners` stage, copied right after the slim step), so an OS update
that keeps the pins does not download them again; a new pin does. Their hashes and the image's list of runners are a
small separate layer (`play-runners-check`).

**Codecs and licences.** GE-Proton ships as released, with its own GStreamer and FFmpeg (H.264, AAC and others), as
the owner decided for ADR-025 (2026-11-10: "ship them as other gaming distributions do"). Its own notice
(`LICENSE`, `LICENSE.OFL`, `PATENTS.AV1` at the runner's root) covers Proton (BSD-3-Clause), Wine, vkd3d-proton and
GStreamer (LGPL), DXVK and FAudio (zlib), wine-mono (MIT) and its fonts (OFL-1.1); `runner.json` sums it up as
`BSD-3-Clause AND LGPL-2.1-or-later AND LGPL-2.0-or-later AND Zlib AND MIT AND OFL-1.1` with the release page as
`source_url`, and Settings → About shows both. The owner's ask to mirror the exact sources of every shipped release
(ADR-025) is not done yet: About links the upstream release.

Wine stable is Wine as released, LGPL-2.1-or-later, plus the libraries Wine compiles into its PE modules from its
own source tree (the Kron4ek build uses no system copies): capstone (BSD-3-Clause, NCSA), compiler-rt (NCSA or MIT),
FAudio and zlib (Zlib), fluidsynth and vkd3d (LGPL-2.1-or-later), gsm (TU-Berlin-1.0), jpeg (IJG), jxr
(BSD-2-Clause), lcms2, musl, libxml2 and libxslt (MIT), ldap (OLDAP-2.8), mpg123 (LGPL-2.1-only), libpng
(libpng-2.0), libtiff (libtiff), tomcrypt (public domain or WTFPL). `runner.json` sums it up as
`LGPL-2.1-or-later AND LGPL-2.1-only AND BSD-3-Clause AND BSD-2-Clause AND NCSA AND MIT AND Zlib AND IJG AND
libpng-2.0 AND libtiff AND OLDAP-2.8 AND TU-Berlin-1.0 AND WTFPL` (the format's licence limit went from 128 to 256
bytes for it, 05 section 4.4) and points `source_url` at WineHQ's source tarball of the same release
(`https://dl.winehq.org/wine/source/11.0/wine-11.0.tar.xz`), which the Kron4ek build compiles unpatched; Settings →
About shows both. The archive ships no licence text, so the texts travel in the pin folder:
`image/play/runners/Wine11/licences/` holds Wine's `COPYING.LIB` and `LICENSE` and each library's licence file,
copied unchanged from that source tarball (`licences/README` lists them; `scripts/lint-text.ps1` allows their tabs
and page breaks), and `install-runners.sh` lays it over the tree as `/usr/lib/ruyaos/play/runners/Wine11/licences/`.

**Licence texts in every runner (RUY-37).** `install-runners.sh fetch` installs every file of a pin folder other
than `pin` (`runner.json`, `licences/`) into the runner's tree at the same path, refuses one the release already
has (our files never replace the release's), and fails the build when the tree has no licence text at its root (a
`LICENSE*`, `LICENCE*` or `COPYING*` file of the release, or a file in `licences/`). The host fixtures in
`scripts/test-vm-checks.sh` cover all three.

**Another runner** is a new folder in `image/play/runners/` with its `pin` and `runner.json`, its `L+` line in
`ruya-play-platform.conf` (`services/ruya-play/tests/platform.rs` holds the two together) and a row in the table
above. The families are GE-Proton and Wine stable only (RUY-915); Wine staging, Wine-GE and UMU-Proton are not
shipped, and a package that needs one bundles it.

**Retention (RUY-37).** The image keeps **one or two GE-Proton majors**: the current one, and after a major bump
the one before it (a `ProtonGE<major>` folder each, `org.ruyaos.Play.Runner.ProtonGE<major>//1`), so a game
installed against the old major still finds it. A bump adds the new major's folder beside the old one; the major
before that is removed in the same change. `services/ruya-play/tests/platform.rs`
(`the_image_runners_keep_the_retention_rule`) fails on a table with no `proton-ge` runner, with a third major, or with
two folders of one major (counted by the `runner.json` family and version). Today there is one (GE-Proton 11).

## The ruyaos Flatpak installation (not packages)

ADR-048 A15.6 and ADR-015 A1.2/A2 (RUY-1643): the image's own read-only Flatpak installation `ruyaos`, at
`/usr/lib/ruyaos/flatpak` (`/usr/share/ruyaos/flatpak/ruyaos.conf`, linked to `/etc/flatpak/installations.d/ruyaos.conf` by tmpfiles at every boot), with no remote: it updates with the OS only.
How it is built and checked: [`01-platform.md`](specs/01-platform.md) §3 item 16; `scripts/build.sh`'s pre-stage
(`scripts/lib-flatpak-repo.sh`) and the stages `flatpak-platform`, `flatpak-runtime` and `first-party` of `image/Containerfile` run
`image/flatpak/build-installation.sh`.

| In the installation | What | From | Size |
|---|---|---|---|
| `org.fedoraproject.KDE6Platform//f44` | the Qt 6 runtime every first-party app runs on (ADR-015 A2.1: Fedora's KDE 6 runtime, Qt 6.11 like the shell's RPMs) | Fedora's OCI image `registry.fedoraproject.org/f44/flatpak-kde6-runtime`, pinned by manifest digest in `image/flatpak/pins` (`2fa61fec...0944`, Fedora release 22); the source offer is Fedora's SRPMs | **1768 MiB** installed (the image's `org.flatpak.installed-size` label; the download is 667 MiB); to be measured in the image (RUY-1368 D) |
| `org.fedoraproject.Platform.GL.default//f44` | Mesa for the runtime (its `org.fedoraproject.Platform.GL` extension point) | `registry.fedoraproject.org/f44/mesa`, pinned the same way (`a0ba0759...cb63`) | **369 MiB** installed (label; the download is 103 MiB) |
| `org.ruyaos.BasePlatform//f44` | our own app runtime (ADR-015 A5, RUY-2549): Qt Quick, Mesa and what they link to; no app uses it yet | the image's own packages, file by file (`image/flatpak/runtime`: `roots` says what goes in, `packages` which packages may give files, each with a reason), and three small files carried in `image/flatpak/runtime/files` (MIT, from Fedora's `flatpak-runtime-config`); nothing is downloaded for it. The list with versions, licences and source packages: `/usr/share/ruyaos/flatpak/runtime-packages` | **327 MiB** installed, **121 MiB** compressed (2026-12-30); the build stops above 133 MiB compressed |
| `org.ruyaos.Platform//0` | the platform extension (ADR-015): the RuyaKit and RuyaPlatform QML modules in `qml/`, `libruyakit.so` and `libruyaplatform.so` in `lib/`, the fonts' licence texts; mounted at `/app/ruyaos` of an app that declares it | `shell/kit`, built by `flatpak-builder` with `KDE6Sdk//f44` from `shell/kit/org.ruyaos.Platform.json` (a module the first app's manifest includes) | to be measured (the spike's probe extension was 179 KB) |
| `org.ruyaos.RomManager//stable` | the ROM Manager (ADR-048, RUY-1408), the first app of `manager-apps` | `apps/rom-manager/org.ruyaos.RomManager.json`, built by `flatpak-builder` | to be measured (the spike's probe app was 17 KB) |

**The SDK is not in the image.** `org.fedoraproject.KDE6Sdk//f44` (`registry.fedoraproject.org/f44/flatpak-kde6-sdk`,
pinned as a `build` ref, `9d167593...c2b1`; 1529 MiB download, 5359 MiB installed) goes only into the podman volume
`ruyaos-flatpak-sdk-<hash of the build pins>` of `scripts/build.sh`'s pre-stage, which builds the extension and the
apps into `output/flatpak-repo` before `podman build` (`flatpak-builder` needs bwrap, which cannot start inside
`podman build`: its `/proc/sys` is read-only). The build host keeps the volume, so the SDK is downloaded once per pin;
no image layer holds it.

**Why the extension is built inside the app's build.** ADR-015 A2.2 puts the extension point on each app, not on the
runtime (the runtime is Fedora's). Flatpak builds an extension only against an installed parent that declares its
extension point (`flatpak build` stops with "No extension point matching ..."), and the ROM Manager needs the extension
to build (it links `libruyakit` and compiles its QML against both modules). So the manifest declares the extension point
with `"bundle": true` and builds `shell/kit/org.ruyaos.Platform.json` as its first module, with the prefix
`/app/ruyaos`: `flatpak-builder` exports `/app/ruyaos` as its own ref `runtime/org.ruyaos.Platform/x86_64/0` and leaves
the empty mountpoint in the app's commit. A second first-party app builds against that extension with
`add-build-extensions` (not wired yet: `image/flatpak/first-party`).

**Size and layers.** The runtime and GL add about 2.1 GiB to `/usr` (the labels' installed sizes) and about 770 MiB to
the image as a container (their downloads). They are a layer of their own (the `flatpak-platform` stage, copied right
after the runners), which stays as it is while `image/flatpak/pins` and `build-installation.sh` do. Our own runtime is the
next layer (`flatpak-runtime`'s delta): it changes when one of its packages does. The extension and
the apps, with the objects and refs they add, are the third layer (`first-party`'s delta), so an app-only change adds a
small layer. Measured numbers (the image's size, the layer delta of an app-only rebuild): RUY-1368 D.

**Bump.** A new Fedora release of the runtime is a new digest in `image/flatpak/pins` (how to find it: the file's
header); bump the runtime, GL and the SDK together. Our own runtime follows the image's packages by itself. When its
build names a package that is not in `image/flatpak/runtime/packages`, find out what links to it before adding it; a new
Fedora release also needs the branch in `image/flatpak/runtime/metadata`; compare the three files of
`image/flatpak/runtime/files` with that release's `flatpak-runtime-config`.

## Bundled assets that are not packages (licences)

- **Sounds (T-227):** `/usr/share/ruyaos/sounds/dreamglass/` (the UI cues and the ambient pad, about 1.1 MB) is generated by `scripts/make-sounds.py` from numbers alone, no outside samples, and dedicated to the public domain under **CC0 1.0**; the notice is `theme.json`, the theme's README and `/usr/share/licenses/ruyaos/LICENSE-Sounds.txt`. The same files are also embedded in `ruya-shell` as a Qt resource (the Windows dev build and a fallback).

