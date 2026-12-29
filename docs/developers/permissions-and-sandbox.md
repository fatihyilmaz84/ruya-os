# Permissions and sandbox rules

Your game runs in a Flatpak sandbox as the profile's own Unix user. What it may touch is what you list in the manifest's `finish-args`, and **the player sees that list in plain words before installing**. Ask for as little as possible: every extra line is a reason not to install, and some lines make a Standard profile ask for a parent's PIN.

*Checked against the code as of 2026-11-06. Items marked **planned** are not built yet.*

## What games usually need

```json
{
  "finish-args": [
    "--socket=wayland",
    "--device=dri",
    "--device=input",
    "--socket=pulseaudio"
  ]
}
```

| Flag | Why | What the player is told |
|---|---|---|
| `--socket=wayland` | draw to the screen | nothing (not listed) |
| `--device=dri` | the GPU (OpenGL, Vulkan) | nothing |
| `--device=input` | game controllers (`/dev/input`); needs Flatpak 1.18 as in Fedora 44, older ones only know `--device=all`. RuyaOS grants it to every app at launch *(experimental, RUY-837)*, because many games lack it; ask for it anyway (the Store lists what your manifest asks) | "Uses game controllers" |
| `--socket=pulseaudio` | sound; this is the route RuyaOS provides for audio ([Audio and video](audio-and-video.md)) | "Plays sound" |
| `--share=network` | online play, downloads, cloud saves of your own. **Only if you need it** | "Uses the network" |

Use `--socket=wayland`. An X11-only game (`--socket=x11` or `--socket=fallback-x11` and no `--socket=wayland`) runs on a private X server of its own (*experimental*, [fullscreen-and-lifecycle.md](fullscreen-and-lifecycle.md)); do not add X11 next to Wayland, the console never uses it then. Do not add `--share=ipc` unless a library demands it.

With `--share=network`, names resolve through the console's DNS (systemd-resolved). The console does not answer or ask LLMNR, and resolved's mDNS is off: a bare name such as `nas` or a `nas.local` name gets no answer from the system resolver. What still resolves: IP addresses and ordinary DNS names, including the names and search domain your home router hands out (for example `nas.fritz.box`). A game with LAN play, a media player that streams from a NAS or a casting app does its own discovery (mDNS with a resolver you ship, since the sandbox has no nss-mdns; SSDP/UPnP; a broadcast: `--share=network` allows all of them) or takes an address from the player's settings. The console itself does not answer mDNS for its name either: a casting receiver announces itself with its own mDNS. Since RUY-18 (2026-11-15) the resolver is set this way on purpose: an app that relied on resolving bare or `.local` names through it gets "name not found".

## What the Store shows, and what is "High risk"

The Store reads your app's metadata and lists these, in this order (`ruya-store`, `shell/qml/AppDetailPage.qml`):

| Your `finish-args` | Listed as | Risk |
|---|---|---|
| `--share=network` | "Uses the network" | |
| `--filesystem=home`, `--filesystem=~...`, `--filesystem=xdg-documents`, `xdg-download` and the other `xdg-*` | "Reads and writes files in your home folder" | |
| `--filesystem=host`, `host-os`, `host-etc`, or any absolute path | "Reads and writes all files on this device" | **High risk** |
| `--device=all` | "Accesses all devices" | **High risk** |
| `--socket=pulseaudio` | "Plays sound" | |
| `--device=input` | "Uses game controllers" | |
| `--socket=session-bus`, or `--talk-name=org.freedesktop.Flatpak` (also `--own-name`) | "Can control other programs on this device" | **High risk** |

Some of these rows ask for access the console withdraws from every app at run time (`home`, `host`, `host-os`, `session-bus`, Flatpak talk; see "Withdrawn from every app" below): the Store still lists and risk-gates what your manifest asks, but your app never gets it. Everything not in the table (Wayland, DRI, `--share=ipc`, `--talk-name=` for other names, ...) is not shown. Entries you remove with `!` or `--no...` grant nothing and are not listed.

**High risk** means a warning badge and warning-coloured text on the app page. For a **Standard profile**, installing the app, and updating it when the update *adds* a high-risk permission, asks for an **admin's PIN** first; admins install directly. The same goes while the console cannot read what your app asks for (no network). The approval is for what the page showed: a version that asks for another high-risk permission is not installed until an admin approves that too. An update that only adds harmless permissions starts at once, and the page says "The update adds: ..." so nobody is surprised. In short: **do not use `--device=all`, `--filesystem=host` or `--talk-name=org.freedesktop.Flatpak`**; none of them is needed for a game. `--device=all` is the lazy way to get controllers, `--device=input` is the right one.

## What the console refuses and what it does not

- **Refused:** an app from a remote whose signature does not verify (the Store reports `signature`), and an unsigned remote at all: `AddRemote` never passes `--no-gpg-verify`, and removes a remote that ended up unsigned. Publishing needs a signed repository ([Publishing](publishing.md)).
- **Refused at install and update:** an app that asks for a whole folder and for something below it ("A whole folder, or one of your own" below; built, RUY-2223; VM check pending). Nothing is deployed, and an installed version stays as it is. The reason names both entries, `<your id> asks for ~/Games and for ~/Games/MyLauncher below it: ...`: read it in the `detail` of the Store1 job (`ListJobs`, `JobChanged`), or in the journal (`journalctl -b -u ruya-store`), in the line `ruya-store: <job> failed (failed): ...`.
- **Never allowed by the platform:** third-party apps outside Flatpak, apps run as root or as the shell's user, and anything that starts by itself from removable media. These are not options in the manifest; they are the console's rules.
- **Not refused:** no other permission stops an install. It is shown, or withdrawn as listed below, and, if high risk, gated by the PIN. The review you will go through when you publish (**planned**, Flathub-style, see [Publishing](publishing.md)) is where an unreasonable list gets questioned.
- **Withdrawn from every app, always** (spec 01 section 3 point 15; built, VM check pending): whatever your manifest asks, your app never gets `--talk-name=org.freedesktop.Flatpak` (so no `flatpak-spawn --host`), `--talk-name=org.freedesktop.systemd1`, `--socket=session-bus`, `--socket=system-bus`, `--filesystem=host`, `host-os`, `host-root`, `home` (or `~`), `xdg-config`, `xdg-data`, `xdg-run/bus`, `xdg-run/systemd`, `/var`, `/run`, `/var/run`, `/home`, `/var/home`, `/sysroot` or `/ostree`, in any mode (built, RUY-1512, RUY-2219; VM check pending). Flatpak itself (1.18.6, the console's version) refuses `--filesystem=/`, bare `xdg-run` and `xdg-run/`: `flatpak build-finish` fails on them and a metadata or override file that names them loses the entry, so no app gets them either (RUY-1550); the same goes for `xdg-state`, which it does not know. The console removes them for every app with one system-wide Flatpak override, and no admin, player or user override can give them back: the console writes per-app overrides only to remove access, and Flatpak's per-user folder is an empty one in the image that nobody can write. What your app sees: the `org.freedesktop.Flatpak` name is unreachable, so `flatpak-spawn --host` fails; the home folder it sees is its own `~/.var/app/<id>`; the bus is the filtered proxy. Your app keeps the filtered session and system bus (`--talk-name=` for other names, `--system-talk-name=org.ruyaos.Platform1`, portals) and its own data directories. A tool that runs programs on the host (a Proton manager, for example) loses that function on this console. Other spellings of the same access are withdrawn from your app alone, when the Store installs, updates or rolls it back, before anything is deployed, and at every start of the console, so a newer rule also holds for an app installed before it (built, RUY-1482, RUY-2225; VM check pending): every other `xdg-run` entry (keep your sockets in `xdg-run/app/<your id>`, which your app has without asking; `xdg-run/pipewire-0` stays), every path under `/run`, `/var/run` or `/var/lock`, every writable entry at `/sys` or below (`/sys:ro` stays; built, RUY-2223, VM check pending), other spellings of `/` and `/var` (`//`, `/var/`), the other spellings of `~` (`~/`, `home/`) in any mode, everything that holds other apps' data or the console's (the next point), everything below a folder an app can write ("A whole folder, or one of your own" below), any write under another `~/.something`, `xdg-config/`, `xdg-data/` or `xdg-cache`, any path with `..` or a `\`, every relative location the console does not know (one a later Flatpak learns, for example; kept are only `host-etc`, `xdg-download` and the other XDG user folders, home folders such as `~/Games`, each as a whole, and the entries this list keeps), and a `--talk-name=` wildcard (such as `org.freedesktop.*`) that covers a withdrawn name. The exceptions under `/run` hold only for the exact spelling (no trailing `/`, no `.`, `..` or `//`): `/run/udev` is that exact token only, `/run/media`, `/run/media/<user>` and a drive's own folder `/run/media/<user>/<label>` in either mode, and `/run/ruya-ui` and below read-only only, so write `--filesystem=/run/ruya-ui:ro`. That folder holds one `ui.json` per profile, readable only by that profile's user, with the console's look and sound settings (theme, effects tier, UI size, reduced motion, safe-area margin, language, Confirm button, the controller family of the last press, sound theme and gain; written by the shell since RUY-1782). The values are the console's, the same in every profile's file, and the sound theme may carry the name of one the owner imported (`user:<name>`); the kit's app host reads it for you and keeps the kit's look in step with the console, live (`RuyaAppHost::install()` in your `main()`; built, VM check pending, RUY-1783; experimental, for the console's own apps until the app template): it reads only your user's own folder, and its format is an experimental draft, so read it only through the kit. The mode is read as Flatpak reads it: the path ends at the first `:`, and a suffix that is not exactly `ro`, `rw` or `create` counts as read-write; a blank in an entry is a part of it. Read-only access elsewhere stays (`--filesystem=xdg-config/kdeglobals:ro`), and so does a write to a whole home folder that is not a dot-folder (`--filesystem=~/Games:rw`). A permission written into your app's override by hand is withdrawn the same way, and a restore or reset in Settings writes the withdrawals again. If the Store cannot read the metadata it is about to deploy, the install, update or rollback fails with that reason, and nothing is deployed. Like every override, the withdrawals take effect the next time your app starts. To see them: `flatpak override --system --show <your id>` on the console. Do not rely on any of them: ask for exactly what you use, read-only where you can. If your game needs a socket under `/run` or `xdg-run` (speech-dispatcher, gamescope) or writes into `xdg-data`, tell the console's maintainers rather than working around the withdrawal. Until a later version of the Store page separates them, such withdrawals show among the ones an admin made.
- **Withdrawn read-only too: other apps' data and the console's** (built, RUY-2219; VM check pending). No mode and no spelling gives your app:
  - `~/.var` and below, so also `~/.var/app/<another app>`;
  - `~/.local`, and `~/.local/state` and below;
  - `~/.config` and `~/.local/share` as a whole (the other spellings of `xdg-config` and `xdg-data`);
  - a `ruyaos` or `ruya-*` folder in the config, data or cache folder;
  - every path below `/home`, `/var/home`, `/sysroot` or `/ostree`.
- **A whole folder, or one of your own** (built, RUY-2223; VM check pending). Ask for a whole folder or for one below it, never both; below it, the folder is private to your app.
  - *Whole folders you can get:* a home folder without a dot (`~/Games`), an XDG user folder (`xdg-documents`), the drives (`/run/media`, `/run/media/<user>`, or one drive as `/run/media/<user>/<label>`), `/tmp`, `/var/tmp`, `/media`, `/mnt` and `/var/mnt`. Your app then shares it with the player and every other app that asks for it.
  - *Something below one of them* (`~/Games/MyLauncher`, `xdg-documents/MyGame`) is withdrawn in every mode, read-only too. If you asked to write below a home folder or a user folder, your app gets that **first folder** as its own instead: `~/Games` is then `~/.var/app/<your id>/Games`, `xdg-documents` is `~/.var/app/<your id>/Documents`. Your app reads and writes `~/Games/MyLauncher` as before and its files stay, but no other app and no file manager finds them in the player's `~/Games`, your app does not see the player's files there, and they go when your app's data is removed. **No saves there:** the planned backup does not cover a private folder; saves belong in `$XDG_DATA_HOME` ([Saves and data](saves-and-data.md)).
  - *The exception:* when the player's own `~/Games`, or the path below it that you asked for, is a link, your app may not start, or it finds an empty folder that keeps nothing. The console never follows that link for you.
  - *No private folder* for a read-only entry, or for something below a drive, `/tmp`, `/var/tmp`, `/media`, `/mnt` or `/var/mnt`: those are only withdrawn.
  - *Both* (`~/Games` and `~/Games/MyLauncher`, in any mode or spelling): the Store does not install or update your app (`refused`): the player reads that only its maker can fix it, the journal of `ruya-store` names both entries, and the console offers an update again only once you publish another commit. Keep the whole folder, or only the one below it.
  - *Test it through the Store.* `flatpak install` on a command line writes no override, so your app then runs without any of this. Install your build from a signed remote with the console's Store ([Publishing](publishing.md)).
- **What a withdrawn path without a private folder looks like to your app:** it is missing, or it is an empty folder. Your app gets no error that says why, and what it writes there is lost when it closes. So do not take an empty folder for "the player has no files".
- **What to do instead:**
  - *Your own files:* remove the entry from your manifest and use `$XDG_DATA_HOME`, `$XDG_CONFIG_HOME` and `$XDG_CACHE_HOME`. They lie in your own `~/.var/app/<your id>`, which needs no permission and is always yours. Do not name a folder below it either (`~/.var/app/<your id>/data/x`): the console withdraws that entry too, and your app finds that folder empty.
  - *Another app's data:* there is no replacement. A launcher cannot list the games of another launcher from its folder.
  - *The player's ROMs:* they come through [the ROM door](roms.md), not through a folder.

## The player can withdraw permissions

An admin can **withdraw** some of your app's permissions after install, for every profile on the console (Settings > Privacy > App permissions, and the Permissions row on your app's page; spec 03 section 4.4, RUY-744): the **network**, **all devices** (your app keeps `--device=input` and `--device=dri`, so controllers and the GPU still work, and any narrower device it asks for itself; the rest of `/dev`, such as `/dev/bus/usb`, goes) and **broad file access** (the home folder and whole-system paths: every path of your list that makes them up, the `xdg-*` entries such as `xdg-download` or `xdg-run/...` counted as home files). The console does this with a system-wide Flatpak override (`flatpak override --system`, only ever negations), which takes effect the **next time your app starts**; a running app keeps what it started with, and uninstalling the app drops the override. So cope with it: start without the network and say so instead of hanging or crashing; keep your saves in your own data directory (`$XDG_DATA_HOME`, which no withdrawal touches) rather than in the home folder; ask for the devices you use by name rather than through `--device=all`. Sound, the session bus and controllers cannot be withdrawn.

## The console's own permissions, per profile

Besides the sandbox, the console keeps a second kind of permission: what your app may use of the console's own door, `org.ruyaos.Platform1` (*experimental*, [api-surface.md](api-surface.md)). These are **per profile**: each player decides for their own profile, an admin for any profile, and a temporary guest keeps nothing (spec 03 section 4.4). Each permission is in one of three states: **allowed**, **denied**, or **not chosen yet**, which is the permission's default:

| Permission | Default while not chosen | What it covers |
|---|---|---|
| `lifecycle` | allowed | your app's lifecycle events ([fullscreen-and-lifecycle.md](fullscreen-and-lifecycle.md)) |
| `rom.<sha1>` | ask | one of the player's ROMs, by its SHA-1 (the record hash: for a multi-disc set, its first disc's) |
| `roms.<system>` | ask | every ROM of one system, such as `roms.snes` |
| `roms.all` | ask | the player's whole ROM collection |
| `roms.manage` | allowed, and only an admin can change it | managing the collection: the ROM Manager's own interface ([The ROM manager door](rom-manager-door.md), *experimental*, first-party only; it admits only the console's own manager apps, listed by the image and installed with it, in an instance the console launched, never a guest; that list is the only gate while this is not chosen, and no app can add itself to it, so your app's calls are `not-allowed` whatever this says) |
| `saves.manage` | allowed | the player's saves and their older versions: the Saves app's own interface ([The saves door](saves-manager-door.md), *experimental*, first-party only, admitted as above: your app's calls are `not-allowed` whatever this says) |

"Ask" means your app gets nothing until it asks and the player answers; a permission nobody chose is never a silent no that your app cannot recover from. The player can answer **Always** (stored for the profile), **Only this time** (kept in memory until your app's instance closes, never stored) or **Don't allow**, and can change a stored answer later in Settings; taking a permission back, or setting it back to "not chosen", ends what your running app holds of it at once, though a file it already opened stays open. A ROM the player picks for your app, or the one a game was started with, is that ROM only: it never grants a whole system or the collection. Per profile the console keeps at most 512 choices for your app, of which at most 256 are `rom.<sha1>` ones; a choice beyond that is not stored (the player's answer then counts only this time, and Settings shows `limit-reached`), and a `roms.<system>` of a system the console does not know is refused as `invalid-argument`. Your app never sets these itself: they are the player's answers to the ROM door below.

**An answer is for your app, not for its id** (*experimental*; spec 03 section 4.4). The console stores it with the build that asked and with who made it, and asks the player again when it cannot tell that a new build is yours:

| Your app comes from | After an update |
|---|---|
| a signed `.play`, updated with the same developer key (or one you rotated to) | the answers stay |
| a remote the player added, such as Flathub, updated from there | the answers stay |
| an unsigned `.play`, or a single `.flatpak` file | the player is asked again after every new build |
| another source than before: another remote, another key, unsigned before and signed now | the player is asked again |

Until then your calls get `not-allowed`, as before the first answer. So ask when your app needs the ROMs, not only at its first start, and never store "the player allowed this" yourself. When your app is removed, its answers go; installed again, it asks again. Sign your `.play` if you want the answers to stay.

## Who is playing

Which seats are taken, whether a seat lost its controller and each player's colour (`org.ruyaos.Platform1.Players`, *experimental*) need no permission of the table above: the answer says nothing about a person, so any app that has the door may ask, and the player is not asked. A player's name, picture and an ID made for your game are planned and will need that person's own yes. See [Who is playing](players.md).

## ROMs: the ROM door

An emulator or a recomp asks for the player's ROMs through the console's ROM door, `org.ruyaos.Platform1.Roms` (*experimental*), with the same one bus permission, `--system-talk-name=org.ruyaos.Platform1`; the player's answers are the `rom.*` and `roms.*` permissions above. The door, its calls and statuses, multi-disc sets and how to open one by path are in [ROMs](roms.md).

## Files: use the data directory and portals

- Your own data goes in `$XDG_DATA_HOME`, `$XDG_CONFIG_HOME` and `$XDG_CACHE_HOME` and needs **no permission** ([Saves and data](saves-and-data.md)). Never ask for `--filesystem=home` to store saves.
- A file the *player* chooses (a ROM, a mod, a picture) is meant to go through the **file chooser portal**: the sandbox gets the one file the player picked, with no permission in the manifest. **The portal backend that draws such dialogs in the shell, controller-navigable, is not built yet** (spec 03 section 4.4, "Gap to spike"). Until it exists, do not depend on a file chooser; read from a folder inside your data directory, or from removable media (media access for Flatpak apps is left to the Media work) and say so in your README.
- Removable media never auto-runs anything.

## The rest of the sandbox

- The profile's home is private (mode 0700): other profiles and the administrator cannot read your game's data; only the console's services can.
- Your game cannot start other programs on the host, see other apps' data, or change the system. The runtime and your `/app` are read-only.

## Check what you have

```sh
flatpak info --show-permissions org.example.MyGame
flatpak run --command=sh org.example.MyGame
```

The first prints your final permissions as Flatpak sees them (the Store derives its list from the same data). The second opens a shell inside the sandbox to see what is visible.

## Checklist

- [ ] The permission list contains only what the game needs (`wayland`, `dri`, `input`, `pulseaudio`, and `network` if you go online).
- [ ] No `--device=all`, `--filesystem=host` (or `host-os`, `host-etc`, absolute paths), `--socket=session-bus` or `--talk-name=org.freedesktop.Flatpak`.
- [ ] No `--filesystem=home` and no `xdg-*` filesystem access for saves.
- [ ] Every folder you ask for is a whole folder or one below it, never both; below it, you are content with a private one, and no save lies there.
- [ ] You tested the build as the Store installs it, not only with `flatpak install`.
- [ ] No entry for other apps' data or the console's, not even read-only: `~/.var/...`, `~/.local`, `~/.local/state`, `~/.config` or `~/.local/share` as a whole, `/home`, `/var/home`, `/sysroot`, `/ostree` ("Withdrawn read-only too" above). Your own files go to `$XDG_DATA_HOME`, `$XDG_CONFIG_HOME` and `$XDG_CACHE_HOME`, which need no entry.
- [ ] No `xdg-run/...` or `/run/...` entry, and no write to `xdg-config` or `xdg-data` (except `xdg-run/app/<your id>`, `xdg-run/pipewire-0`, `/run/media` and `/run/ruya-ui:ro`): the console withdraws them ("Withdrawn from every app, always" above).
- [ ] Network is requested only if the game uses it, and you can say what for.
- [ ] `--socket=wayland`, or X11 only if the game cannot do Wayland.
- [ ] An update does not add a permission without a reason; if it must, your release notes say why.

## Sources

Checked on 2026-11-06 against: `services/ruya-store/src/appstream.rs` (`permissions()`: which flags map to which key, negated entries ignored); `shell/qml/AppDetailPage.qml` (`highRisk`, the texts); `docs/specs/03-services-and-apps.md` sections 4.2, 4.4 (as built T-111, T-152, T-156); root `CLAUDE.md` (security invariants); `docs/specs/00-overview.md` ADR-002, ADR-004; `man flatpak-build-finish` (Flatpak 1.18.4); `samples/hello-game/org.example.HelloGame.json`; `flatpak info --show-permissions` run on the sample. Updated on 2026-11-29 for RUY-1357 (the ROM door) against `api/dbus/org.ruyaos.Platform1.xml` (Roms, the Manage additions), `services/ruya-platform/src/roms.rs`, `src/roms_dbus.rs`, `src/capabilities.rs` and `src/store.rs` (the caps) and ADR-048 A10, A11. Updated on 2026-12-05 for RUY-1482 (the per-app withdrawals) against `services/ruya-flatpak/src/escape.rs` and `services/ruya-store/src/overrides.rs` (`render`). Updated on 2026-12-05 for RUY-1456 (the withdrawals) against `image/rootfs/usr/share/ruyaos/flatpak/global-override`, `image/rootfs/usr/lib/systemd/user.conf.d/50-ruyaos-flatpak.conf`, ADR-048 A15 and its amendment, and a run of `vm-platform-check.sh sandbox` on the Dell (Flatpak 1.18.4) with the override installed by hand. Updated on 2026-12-05 for RUY-1308: the ROM door's section moved to [ROMs](roms.md); the permission table stays here.
