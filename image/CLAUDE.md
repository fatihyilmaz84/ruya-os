# image/ — rules for the bootc OS image

**Build and boot-test every change here** (setup and commands in `docs/dev-setup.md`):

1. In WSL (`wsl -d FedoraLinux-44 -u root`, repo at `/mnt/d/dev/RuyaOS`): `scripts/build.sh <version>`. It must pass `bootc container lint --fatal-warnings`. Then `scripts/make-disk.sh qcow2`.
2. On Windows: `.\scripts\smoke-test.ps1`. It must print `RUYA_BOOT_OK <version>`. When the VM must keep state across boots, use `-Work` (one shared `work.qcow2`); **never copy the disk per task** (`dev-setup.md` "Disk space"). For anything touching updates, boot health or greenboot, also run the update/rollback drill from `dev-setup.md`.
3. To debug a VM:
   - run `smoke-test.ps1 -Keep`, then `ssh -i $env:USERPROFILE\.ssh\ruyaos_dev -p 2222 root@127.0.0.1`;
   - `output\serial.log` holds the full boot console;
   - the shell's log is `journalctl -b _UID=$(id -u ruya-shell)`.
   Put multi-line diagnostics in a script file and `scp` it over; inline quoting through PowerShell → ssh breaks `$?`, `|` and quotes.

Builds take 3–30 minutes (the NVIDIA step is cached unless `image/build/` or earlier layers change); run them in the background.

## Layout

- `Containerfile`: a multi-stage build. Shell and services are built in Fedora containers, then copied onto `quay.io/fedora/fedora-bootc`.
- `build/NN-*.sh`: ordered build steps, bind-mounted (not shipped): repos → base packages → codecs → NVIDIA → slim (`50`; these five are the stage `os-packages`) → services (`96`) → initramfs → branding → guard (`98`) → cleanup. Add steps by number; keep each idempotent and `set -euo pipefail`.
- `rootfs/`: files installed into the image by a `cp --no-preserve=mode` in the Containerfile (not `COPY`: a Windows checkout is all 0777, and a directory a layer introduces keeps that mode on the deployed disk). Files end up 0644, directories 0755; make a script executable with a `chmod 0755` in the same `RUN`. The build fails if anything from `rootfs/` is group- or world-writable. **Prefer `/usr` over `/etc`** (`/usr/lib/systemd/system`, `/usr/lib/sysusers.d`, `/usr/lib/tmpfiles.d`, `/usr/share/dbus-1/system.d`). `/etc` is persistent and 3-way-merged on update. Never put files in `/var`; create them with `tmpfiles.d`.
- `play/`: the Play platform's runners (ADR-038, RUY-34): one folder per system runner under `play/runners/<Name>/` (`pin`: the pinned upstream release; `runner.json`), installed by `play/install-runners.sh` in the `play-runners` stages. A runner is data: add a folder, its `L+` line in `rootfs/usr/lib/tmpfiles.d/ruya-play-platform.conf` and its row in `docs/image-packages.md`, never new build code (05 §6.4).
- `flatpak/`: the image's read-only Flatpak installation `ruyaos` (`/usr/lib/ruyaos/flatpak`, ADR-048 A15.6, RUY-1643): `pins` (the runtime, GL and SDK refs by Fedora image digest), `first-party` (the app manifests built into it) and `build-installation.sh` (the stages `flatpak-platform` and `first-party`, `scripts/build.sh`'s pre-stage that runs `flatpak-builder` in a privileged `podman run` of the stage `first-party-tools` into `output/flatpak-repo` because bwrap cannot start inside `podman build`, and their build-time checks; host fixtures in `scripts/test-vm-checks.sh`). Never run `flatpak` in the final stage (it writes `/var`); copy the stages' results. Its configuration file is `rootfs/usr/share/ruyaos/flatpak/ruyaos.conf`: Flatpak reads extra installations only from `/etc/flatpak/installations.d` (spike, RUY-1855), and bootc keeps a local deletion of an `/etc` file over the image's copy, so the image ships no file under `/etc/flatpak` and `tmpfiles.d/ruyaos.conf` links the file into `/etc` at every boot (`lint-flatpak-global.ps1` rule 7).
- `flatpak/runtime/`: our app runtime `org.ruyaos.BasePlatform` (ADR-015 A5), made in the stage `base-runtime` from the files of the stage `os-packages`, never from a download: `roots` (what goes in: plugins, QML modules, data and libraries opened at run time, one reason per line; what they link to comes by itself), `packages` (every package that may give files), `files/` (three files no package has, with their origin), `budget`, `metadata` and `build-runtime.py` (each check is a command on a file tree; fixtures in `test-vm-checks.sh`, section `base-runtime`). `50-slim.sh` ends the stage `os-packages`; no later stage may install or change a package.
- `bib/`: bootc-image-builder config. `config.toml` is git-ignored because it holds dev credentials.

## Rules

- **Never ship private keys or credentials.** The NVIDIA step deletes the akmods private key and asserts that it's gone; keep that assertion.
- **Keep the image small (T-195).** Every package group has a reason in `docs/image-packages.md`; a new package or enabled unit needs a row there. `98-guard.sh` fails the build on a banned package (desktop environments, printing, `sssd`, `samba` (except the four libs ffmpeg needs), `qemu-user`, `firewalld`, `cockpit`, ...) and on any enabled unit that is not in `build/enabled-units.txt`. Removals go in `50-slim.sh` only, which refuses a transaction that contains a protected package (`bootc`, `systemd`, `NetworkManager`, `flatpak`, ...) or one nobody asked for; units that stay installed but are off go in `rootfs/usr/lib/systemd/system-preset/45-ruyaos.preset`. Test a change to these scripts in seconds with `podman run --rm -v $PWD/image/build:/b:ro localhost/ruyaos:dev bash /b/50-slim.sh` before a full build.
- Package choices follow ADR-009 (ship all codecs and drivers). Never add `pulseaudio` or `jack-audio-connection-kit` (they conflict with PipeWire), a desktop environment, or a display manager.
- Shell scripts:
  - stay LF (`.gitattributes`);
  - need the exec bit in git (`git update-index --chmod=+x path`);
  - must pass `bash -n` (run it on every script you touch);
  - must not contain Windows-mangled backslashes. Write them with the Write/Edit tools.
- A new service or unit has to be enabled in the Containerfile's `systemctl enable` line (see `services/CLAUDE.md`).
- Keep `RUN bootc container lint` as the last instruction.
- Fast checks before a full build:
  - `bash -n` on scripts;
  - `podman run --rm localhost/ruyaos:dev systemd-analyze verify <unit>` against the last built image, for units.
  The full build plus smoke test above is the real check. CI (`.github/workflows/ci.yml`, job `image`) repeats it on GitHub under KVM on every push and pull request (mapping in `docs/dev-setup.md`, "Local checks and CI").
- **Known VM quirks**, so you don't chase them:
  - WHPX hangs on guest reset, so QEMU runs with `-no-reboot` and `vm-reboot-check.ps1` cold-starts it;
  - use `127.0.0.1`, not `localhost`, for SSH;
  - the VM reaches a WSL registry only through WSL's IP;
  - software rendering is expected, and the VM has no sound card unless you boot with `smoke-test.ps1 -Audio` (`dev-setup.md`, "Audio in the VM"); without one the UI cues are silent.
  - a polkit rule in `/etc/polkit-1/rules.d` does not shadow the one in `/usr/share/...` (both load), and a copied rule needs the right SELinux label: for experiments bind-mount a rule over the original and `chcon --reference` it, then restart polkit;
  - a call over `systemd-run`/`systemctl --machine=<user>@.host` hands its stderr to PID 1, and SELinux lets PID 1 write a pipe of the *calling shell* but not one made by a service, nor a file in `/root` or `/tmp` (`user_tmp_t`): the call then fails with "Connection reset by peer" or hangs. A service gives it a file in its `RuntimeDirectory` (T-162); in a script use `2>&1 | cat` or a file in `/run`. PID 1 reads USB files (`dosfs_t`, `fusefs_t`) only through ADR-036's module;
  - boot experience (T-269): the GRUB config on a disk is written at install time and an image update does not rewrite it (a change to `grub2-static/configs.d` reaches new disks only; older ones get it through `ruya-grub-menu.service` and `custom.cfg`); `/boot` is mounted read-only; Plymouth must have exited before the shell starts (an unprivileged eglfs only gets DRM master when nobody holds it, `plymouth deactivate` is not enough); in the VM the firmware itself prints "BdsDxe" lines and the TianoCore logo, and OVMF treats an Esc in its first second as "enter setup" (`dev-setup.md`, "Boot experience");
  - `make-disk.sh` can fail with "Cannot allocate memory" when `dev.ps1 test` or another heavy build runs at the same time (WSL has 8 GB): run image builds alone.
