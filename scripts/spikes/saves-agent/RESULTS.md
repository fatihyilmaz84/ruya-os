# RUY-136 spike results: the saves agent's sandbox, reflink and exchange (ADR-067)

Dell, 2026-12-24, RuyaOS 0.0.130 (kernel 7.3.10-200.fc44, systemd 259.10, Flatpak 1.18.6), Intel Core i5-10500T, SATA SSD (Samsung 860 EVO, 460 MB/s read), `/var` on XFS with `reflink=1`, SELinux enforcing, profile `ruya-p1` signed in, the ROM Manager running. Run again: copy this folder to the console and, as root, `bash saves-agent.sh all` (about 2.5 minutes); `launch=<installed app> bash saves-agent.sh launch` starts that app on the TV. Everything it makes is named `ruyaspike` and removed again.

Each run is `systemd-run --user --machine=ruya-p1@.host --wait --pipe --collect` with ruya-session's `PROFILE_SCAN_PROPERTIES` minus its `ProtectHome=` ("base") and the properties below. An answer counts only with the look at the disk from outside afterwards; the two agreed for every set. The probe is Python: times of the work are close to a Rust agent's (the file system and SHA-256 dominate), not the same.

## 1. What each set may touch (mode `try`)

`w` written and found on the disk, `r` readable only (a write gives `EROFS`), `-` not there (`ENOENT`).

| Properties beside the base | This app | Its store | Other apps, other stores | Rest of the home | An open folder in another home | `/run/user/1000` |
|---|---|---|---|---|---|---|
| none (`ProtectSystem=strict` only) | w | w | **w** | **w** | **w** | **w** |
| `ReadOnlyPaths=<home>` `ReadWritePaths=<app> <store>` | w | w | **w** | **w** | **w** | **w** |
| `ProtectHome=read-only` | r | r | r | r | r | r |
| `ProtectHome=read-only` `ReadWritePaths=<app> <store>` | w | w | r | r | r | r |
| `ProtectHome=read-only` `ReadWritePaths=<store>` | r | w | r | r | r | r |
| `ProtectHome=tmpfs` `BindPaths=<app> <store>` | w | w | - | - | - | - |
| `ProtectHome=tmpfs` `BindReadOnlyPaths=<app>` `BindPaths=<store>` | r | w | - | - | - | - |
| `ProtectHome=tmpfs` `StateDirectory=<store>` `BindPaths=<app>`, closed (below) | w | w | - | - | - | - |
| the same with `BindReadOnlyPaths=<app>` | r | w | - | - | - | - |
| `ProtectHome=tmpfs` `BindReadOnlyPaths=-<all apps> -<all stores>`, closed | r | r | r | - | - | - |

- `ReadOnlyPaths=` of the home does **nothing**, without a word (RUY-1102 again).
- The tmpfs is mounted read-only: a write beside the binds fails, it is never lost in memory.
- Both binding ways hold the write limit. Only tmpfs hides the other apps' saves, so a link planted in the app's folder leads nowhere even if the agent followed it.
- In every set: `/var/lib` read-only by path, `/var/lib/ruyaos` can be listed (8 names) but its private folders not (`EACCES`), `/tmp` private, a socket of any kind kills the process (`SIGSYS`).
- **Three holes of the base**, open for the Steam reader (`profile-scan`) too until RUY-2219: `/dev/shm` is the profile's own and writable; other processes of the profile can be signalled (tried with signal 0); the cgroup of a running app is writable (its `cgroup.freeze` opened for writing). "Closed" is `PrivatePIDs=yes ProtectControlGroups=yes TemporaryFileSystem=/dev/shm InaccessiblePaths=/var/lib/ruyaos`: all accepted by the user manager, all four shown to work.

## 2. Traps (modes `traps`, `sandbox`)

| Tried | Result |
|---|---|
| `ReadWritePaths=` or `BindPaths=` of a folder that does not exist | the unit fails, exit **226**, nothing runs; with `-` it runs, and the folder cannot be made (`EROFS`) |
| Paths spelled `/home/...` | work: `/home` is followed to `/var/home` |
| The named folder is itself a planted link to another app | **followed**. With `ReadWritePaths=` that app becomes writable by its own path; with `BindPaths=` its content appears under the link's name. Only code that runs unsandboxed as the profile can plant it (`~/.var/app` is not writable for an app) |
| A process killed by the call filter | over `--machine` it is a bare exit 1, with no message. bash (`getpeername` at its start) dies this way |
| A Flatpak app whose manifest asks for `xdg-data:ro` or `xdg-state:ro` | sees neither store place: the first is withdrawn, the second Flatpak 1.18.6 does not know |
| ... `~/.local/state:ro`, `xdg-data/<folder>:ro`, `~/.var/app:ro` | **reads it**: the store in the first two, every app's live saves in the third. The sandbox floor kept read-only grants of these spellings (`ruya_flatpak::escape`); withdrawn since RUY-2219 |

## 3. Who makes the store folder (mode `folder`)

`StateDirectory=ruyaos/saves/<app-id>` with `StateDirectoryMode=0700` does all of it: systemd makes `~/.local/state/ruyaos/saves/<app-id>` before the sandbox closes, sets 0700 again when someone widened it, and binds it writable under `ProtectHome=tmpfs` and `read-only` alike, its parent read-only. No `BindPaths=` for it, no second run. The folders above it are 0755 (the home is 0700). Two facts to know: a planted link in its place is followed; and when it does not exist but `~/.config/ruyaos/saves/<app-id>` does, systemd makes a link to that (its upgrade path).

The other way, a run of its own that may write the folder of all stores, costs 109 to 117 ms more and must run before the first writer, which root cannot know (it does not read the home).

## 4. Between and inside the two mounts (mode `move`)

| | `ReadWritePaths` | tmpfs and binds |
|---|---|---|
| `FICLONE` app to store, store to app | works | works |
| rename, hard link, `RENAME_EXCHANGE` app to store | `EXDEV` | `EXDEV` |
| `RENAME_EXCHANGE` of `data` with `.ruya-staging/run/data`, inside the app's folder | works | works |
| ... when `data` is not there | `ENOENT`: a plain rename is needed | same |
| ... of the app's folder itself | `EXDEV` | `EXDEV` |

`st_dev` is the same on both sides, so only the call itself tells that they are two mounts.

## 5. Time and space of a version (modes `version`, `restore`)

One version: walk, reflink all, `stat` all again, SHA-256 of the **copies**, `syncfs`, manifest with `fsync` and rename. Milliseconds; "whole" includes the unit. Four runs each, cold = caches dropped.

| Data | reflink | SHA-256 | flush and manifest | whole, warm | whole, cold | New disk space |
|---|---|---|---|---|---|---|
| Small: 4 files, 256 KiB | 0.5 to 3 | 2 to 4 | 28 to 33 | 190 to 199 | 334 to 349 | 4 KiB |
| SuperTuxKart's shape: 14 files, 1.3 MB | 3 to 4 | 9 to 11 | 30 to 34 | 200 to 208 | 325 to 340 | 4 to 36 KiB |
| 1 file, 1000 MiB | 0.2 to 3 | 2450 to 2465 | 29 to 40 | 2658 to 2662 | 2786 to 2797 | 4 KiB |
| 2,000 files, 1000 MiB | 164 to 212 | 4638 to 5436 | 45 to 57 | 5095 to 5243 | 5902 to 6039 | about 1 MiB |
| 20,000 files, 78 MiB (the walk's limit) | 1455 to 1714 | 2079 to 2207 | 89 to 205 | 4004 to 4086 | 4753 to 4782 | 12.5 MiB |

- The copy is free, **the hash is the cost**, and a fresh clone is never in the page cache: it is read from the disk even when the source is warm. (SHA-256 of 1000 MiB from memory: 2.1 s here, no SHA instructions; reading it: 2.3 s.)
- Space is shared until the game rewrites a file; then the old version keeps the old blocks.
- Removing four versions: 84 ms (small) to 1.9 s (20,000 files).

A restore (a version of the present data first, then clone back, check, flush, exchange):

| Data | the version | staged and checked | exchange and `fsync` | whole |
|---|---|---|---|---|
| Small | 37 | 10 | 3.3 | 205 |
| 1 file, 1000 MiB | 2346 | 2373 | 3.3 | 4889 |
| 2,000 files, 1000 MiB | 4760 | 5423 | 4.1 | **10396** (9398 in an earlier run) |

## 6. What it costs Session1 (modes `hold`, `launch`)

| | median (min to max) of 20 |
|---|---|
| A bare unit in the profile's manager | 80 ms (67 to 125) |
| Writer with `ReadWritePaths`; with tmpfs and binds; the final set | 107 (98 to 131); 110 (98 to 168); 109 (104 to 166) |
| `ExecStartPre=/usr/bin/true` on a bare unit | 77 (61 to 121): lost in the noise |
| `ListRunning`, idle; while the 1000 MiB version is made | 3.2 (3.1 to 10.1); 3.3 (3.2 to 9.9) |
| `ListRunning` while a `Launch` waits for its app to stop | 3.6 (3.2 to 7.7) |

- While that `Launch` waited, a launch of another id was answered in 6 ms (with `unknown-app`: the throwaway id is not installed). So the wait, which stands before the launch turn, holds up its own call only. The new hold belongs in the same place (`before_launch`).
- **Cancel:** killing the `systemd-run` client leaves the unit **running**. `systemctl --user stop <unit>` ends run and client in 68 ms. ruya-session's helpers have no unit name today (`helper_command`), so the agent's run needs one.
- **`ExecStartPre=` for `recover` does not fit ADR-067:** it runs in the app unit's own sandbox, which is none (it wrote into another app's folder), and its failure is a bare `exit-code` without the `Main processes terminated` line: nothing carries a code (tried with a simple unit, not with app-run's `Type=notify`).

## Not measured

A Rust agent, a hard disk or an SD card, a file system without reflinks, more than one real profile, a power cut during the exchange, and a USB drive (RUY-75).
