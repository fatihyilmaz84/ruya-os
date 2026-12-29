# AppStream metadata

The AppStream file (`metainfo.xml`) is how the console knows your game's name, picture, age rating and controller support. The Store reads it, and so will parental controls. Write it once, validate it, and the same file serves Flathub.

*Checked against the code as of 2026-12-01. Items marked **planned** are not built yet.*

## The rules

- **One file** per app, installed to `/app/share/metainfo/<app-id>.metainfo.xml`, with `<component type="desktop-application">`.
- **The id** is the Flatpak app id and the name of your desktop entry without `.desktop` (see [Getting started](getting-started.md)).
- **Required** (the Store shows an app without them, badly): `<name>`, `<summary>`, `<description>`, `<developer>`, `<metadata_license>`, `<project_license>`, `<launchable type="desktop-id">`, `<content_rating>`, at least one `<release>`.
- **Games add** `<categories><category>Game</category></categories>` here, **and** `Categories=Game;` in the *desktop entry*. They are two files: the Games row of the shell reads the desktop entry, the Store reads the metainfo (it keeps the `Game` name, but shows nothing for it yet).
- **Say what controllers do** with `<supports><control>gamepad</control></supports>` and the `x-ruya-controller` key below.
- **Say what the game contains** with an OARS content rating. Do not leave it out (see below).
- **Only the default language** of name, summary and description is read today; translated strings (`xml:lang`) are ignored. Write the default text in English.
- Validate before every release: `appstreamcli validate --no-net <file>`. Publishing on Flathub additionally requires your screenshots and URLs to be online; `appstreamcli validate` without `--no-net` checks that.

## A complete example

This is the sample game's file (`samples/hello-game/data/org.example.HelloGame.metainfo.xml`), which passes `appstreamcli validate --no-net` (AppStream 1.1.3). The only pedantic note is that Flatpak ids contain capital letters.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!-- SPDX-License-Identifier: CC0-1.0 -->
<component type="desktop-application">
  <id>org.example.HelloGame</id>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>CC0-1.0</project_license>

  <name>Hello Game</name>
  <summary>Collect coins. A tiny sample game for RuyaOS</summary>
  <developer id="org.ruyaos">
    <name>RuyaOS contributors</name>
  </developer>
  <description>
    <p>Move the blue square and collect the yellow coins. Your best score is saved on the console, separately for every profile.</p>
    <p>Hello Game exists to show how a game for RuyaOS is put together: a controller or keyboard, full screen, safe saves and a clean stop. Its source is public domain: copy it and make your own game.</p>
  </description>

  <launchable type="desktop-id">org.example.HelloGame.desktop</launchable>
  <url type="homepage">https://github.com/fatihyilmaz84/ruya-os/tree/main/samples/hello-game</url>
  <url type="bugtracker">https://github.com/fatihyilmaz84/ruya-os/issues</url>

  <categories>
    <category>Game</category>
    <category>ArcadeGame</category>
  </categories>

  <supports>
    <control>gamepad</control>
    <control>keyboard</control>
  </supports>

  <content_rating type="oars-1.1">
    <content_attribute id="violence-cartoon">none</content_attribute>
    <content_attribute id="violence-fantasy">none</content_attribute>
    <content_attribute id="social-chat">none</content_attribute>
    <content_attribute id="money-purchasing">none</content_attribute>
  </content_rating>

  <screenshots>
    <screenshot type="default">
      <image type="source" width="1920" height="1080">https://raw.githubusercontent.com/fatihyilmaz84/ruya-os/main/samples/hello-game/art/screenshot.png</image>
      <caption>Collecting coins; the score is inside the safe area</caption>
    </screenshot>
  </screenshots>

  <branding>
    <color type="primary" scheme_preference="dark">#0e1224</color>
  </branding>

  <releases>
    <release version="1.0.0" date="2026-11-06">
      <description>
        <p>First release.</p>
      </description>
    </release>
  </releases>

  <custom>
    <value key="x-ruya-controller">full</value>
    <value key="x-ruya-launch-mode">fullscreen</value>
    <value key="x-ruya-hero">https://raw.githubusercontent.com/fatihyilmaz84/ruya-os/main/samples/hello-game/art/hero.png</value>
    <value key="x-ruya-logo">https://raw.githubusercontent.com/fatihyilmaz84/ruya-os/main/samples/hello-game/art/logo.png</value>
  </custom>
</component>
```

Replace the licence, the developer, the URLs and the `org.ruyaos` id with yours. The sample's licence is CC0-1.0 (see its `LICENSE`); use the SPDX id of your own licence for `<project_license>`, and CC0-1.0 or MIT for `<metadata_license>`.

## What the console reads, and what for

| Field | Used for | Status |
|---|---|---|
| `<name>`, `<summary>`, `<description>` (`<p>` and `<li>`), `<developer>` | The Store's cards and the app page. The developer is `<developer><name>`, else the older `<developer_name>` | built (`ruya-store`) |
| `<icon>` | A remote icon (`type="remote"`) or the cached icon Flatpak's appstream data holds. This is the Store's icon; the Library's is under [Art](#the-icon-in-the-library) | built |
| `<content_rating>` | The age on the app page ("All ages", "Ages 12+") | built; **limits by age: planned** (T-211) |
| `<supports>` / `<recommends>` with `<control>gamepad</control>` | Controller support, together with `x-ruya-controller` | built |
| `x-ruya-controller` | Overrides the guess from `<control>` | built |
| `x-ruya-hero`, `x-ruya-logo` | The Store's pictures | built |
| `x-ruya-min-api-level` | The lowest API level the app needs, an integer (default 0; missing, negative or not a number counts as 0). The Store hides an app above the console's `RUYA_API_LEVEL` and its page says "Needs a newer RuyaOS" with Install off | built (`ruya-store`, RUY-156) |
| `x-ruya-launch-mode` | How the shell starts the app | **planned**: nothing reads it yet; set `fullscreen` |
| `x-ruya-systems` | For an emulator: the ROM systems it plays, as system ids separated by commas (`psx,snes`; the ids of `/usr/share/ruyaos/systems.toml`). The console offers the app in "Play with" for games of those systems. Rules, all enforced by the code: the `<value>` must sit inside `<custom>`; only the first `<value key="x-ruya-systems">` counts; at most 32 ids, each 1 to 32 characters of `a-z`, `0-9` and `_` (blanks around an id are fine; `all` and `manage` are reserved); one bad id (capitals, a slash, a semicolon, an empty element) or more than 32 ids makes the console ignore the whole value; an id the console does not know is dropped, and a repeated id counts once; the metainfo file is not read at all above 256 KiB. An example is under the table | **experimental** (ADR-048 A13.2, RUY-1413): the console reads it for its Play with choices and the Store lists the app under "Apps that play <system>" (RUY-1685, from the remote's AppStream: whether Flathub carries custom keys into the AppStream it publishes is not verified yet); the console starts the app with the game the player chose ([Started to play a ROM](roms.md#started-to-play-a-rom)) |
| `<screenshots>` with `<image>` and `<caption>` | The picture row on the app page and its full-screen viewer. At most 10, the `type="default"` one first, then file order. The size rule is under the table | built (`ruya-store`, RUY-523) |
| `<releases>` | The newest `<release>` (by `timestamp`, else `date`; on a tie the first in the file) gives the page's Updated row and, for an app that is not installed yet, its Version row (its `version` attribute; an installed app shows its installed version). Its `<description>` (`<p>`, `<li>`) is the "What's new" text, shown only while an update is ready to install | built (`ruya-store`, RUY-523) |
| `<project_license>` | The page's Licence row, shown as you wrote it (an SPDX expression, nothing is checked or translated) | built (`ruya-store`, RUY-523) |
| `<categories>` | The page's Categories row: the first three of your `<category>` names that the console has a word for (list under the table); the others are not shown | built (`ruya-store`, RUY-523) |
| `<url>`, `<branding>` | Flathub and other stores; the console does not show them yet | not used yet |
| `x-ruya-save-paths`, `x-ruya-cache-paths` | Do not use them: nothing reads them, and a file in the app is planned instead ([Saves and data](saves-and-data.md)) | dropped (RUY-135) |

Only apps of type `desktop-application`, `desktop`, `console-application` (or no type) are listed; runtimes and add-ons are skipped.

**An emulator names its systems** inside `<custom>`, next to the other `x-ruya-*` keys (a fragment of its metainfo; the rest is as in the example above):

```xml
<component type="desktop-application">
  <id>org.example.Emulator</id>
  <custom>
    <value key="x-ruya-controller">full</value>
    <value key="x-ruya-systems">psx,snes</value>
  </custom>
</component>
```

With this file the console offers the app in "Play with" for PlayStation and Super Nintendo games. Written without `<custom>` around it, written a second time (the first one wins), or with one bad id (`psx;snes`, `PSX`, `psx,,snes`), the value gives no system at all.

**Screenshot size rule (as of 2026-11-25; the numbers may change with a note here).** Put a `width` attribute on every `<image>` and give its text as a URL the console can reach: an image without a width is never picked by size, and an `<image xml:lang="...">` is ignored. Per `<screenshot>` the console picks two pictures:

- **The picture** (the full-screen viewer): the widest `<image>` that is **at most 1920 px wide**. If none has a width in that range, the `type="source"` image is used as it is, whatever its size; failing that, the first `<image>`. So give at least one image of 1920 px or less; a wider `source` image is only a fallback.
- **The thumbnail** (the picture row): the narrowest `<image>` that is **at least 400 px wide**; if there is none, the picture itself.

A screenshot with no `<image>` is left out. A screenshot that breaks the rule is not dropped, it falls back as above. The `<caption>` is the default-language one. The sample's single 1920x1080 `source` image follows the rule (it is both the picture and the thumbnail); to give the row its own smaller picture, add a second `<image type="thumbnail">` with a `width` from 400 to 1919.

**Releases.** The date is `date="YYYY-MM-DD"` (a time after it is ignored) or `timestamp` in Unix seconds, which wins when both are given. A release with neither counts as the oldest. Only the newest release is read; older ones are ignored.

**Categories the page shows a word for** (others, such as `Game`, are read but not shown): `ActionGame`, `AdventureGame`, `ArcadeGame`, `BoardGame`, `CardGame`, `LogicGame` (Puzzle), `RolePlaying`, `Shooter`, `Simulation`, `SportsGame`, `StrategyGame`, `AudioVideo`, `Player`, `Education`, `Network` (Internet), `Utility` (Utilities).

## Content rating (OARS) and the age limit

Use OARS 1.1, the standard for Flatpak: answer each question for your game, for example with the generator at <https://hughsie.github.io/oars/>, and paste the result. The console turns the **worst** answer into one age label:

| Worst answer | Label |
|---|---|
| all `none` | All ages |
| a `mild` | 7+ |
| a `moderate` | 12+ |
| an `intense` in `sex-*`, `drugs-*`, `violence-sexual` or `money-gambling` | 18+ |
| any other `intense` | 16+ |

The label is shown on the app page ("Ages 12+"). **A game without a `<content_rating>` is shown as "Not rated", never as "All ages"; so do not skip it.** What it will do next (**planned**, T-211, T-212): a parent sets an age limit for a profile; an app above the limit does not launch and cannot be installed for that profile, and **an app with no rating counts as 18+** for restricted profiles. Rate honestly: the rating is yours, the console only applies it.

## Controller support

`x-ruya-controller` has three values: `full` (the whole game plays with a controller, menus included), `partial` (a controller works but some parts need a keyboard or mouse), `none`. The app page says "Full controller support", "Partial controller support" or "Needs a keyboard or mouse". If you leave the key out, `<control>gamepad</control>` alone counts as `partial` and no `<control>` as `none`. The Store hides apps rated `none` unless the player turns on "Show all apps". Add `<control>keyboard</control>` and `pointing` only if they are true; do not claim `gamepad` for a game that cannot be played with one.

## Art

| Key or file | What | Size |
|---|---|---|
| Icon | `share/icons/hicolor/<size>x<size>/apps/<app-id>.png`, and `share/icons/hicolor/scalable/apps/<app-id>.svg` if you have one | square; a PNG of 512x512 (128x128 at least), see below |
| `x-ruya-hero` | Key art behind the app page, 16:9 | at least 1920x1080 |
| `x-ruya-logo` | The card picture of a **game** in the Store. The card is 2:3, so of a 16:9 picture only the middle (about 38 % of its width) shows: keep the subject there. An app's card does not use it, it shows the app's icon ([Cover cards](cover-cards.md)); the spec's separate transparent logo and tile come with the art pipeline (**planned**, spec 02 section 6) | 640x360 or more |

Both keys take a URL (`https:` or `file:`). If a picture is missing the shell draws the app's icon, large, on the icon's colour, and without an icon a generated tile from the app's id and name, so nothing breaks. The Store uses the keys above today; the Games row and Home draw art for **installed** games from the library service, which carries only the icon of an installed app so far ([below](#the-icon-in-the-library)), no hero or card art (spec 03 section 5): an installed game shows its icon there (or the generated tile) until the art pipeline (**planned**) fills it in. All of the sample's art is in `samples/hello-game/art/`, and `art/make-art.py` shows how it was made.

### The icon in the Library

For an installed app the Library shows a **PNG**, never an SVG. It takes the first of these that is good:

1. the largest PNG your app exports, `share/icons/hicolor/<size>x<size>/apps/<app-id>.png`, then the next largest;
2. the largest PNG icon for your app in the AppStream data of the remote it was installed from.

Good means square, 128 to 1024 px a side and at most 2 MiB. The name of the size folder counts first: a 512 px file in `64x64` is never looked at, so put each PNG in the folder of its real size. The console shows a copy of at most 512 px and never scales a small one up. An app that exports only an SVG has an icon only when its remote made a PNG from it; a bundle (`.flatpak`) or a local install has no such remote, so there an SVG alone gives no icon. With no good icon at all, nothing breaks: the Library shows the app without one. So export a 512x512 PNG, also when you have an SVG, as `samples/hello-game` does (`data/org.example.HelloGame.png`).

## Checklist

- [ ] `appstreamcli validate --no-net` passes.
- [ ] Id, desktop-entry and metainfo file names agree; the desktop entry has `Categories=Game;`.
- [ ] `<content_rating>` is present and honest.
- [ ] `<supports><control>gamepad</control></supports>` and `x-ruya-controller` say what is true.
- [ ] `x-ruya-hero` (16:9, 1920 px or more) and, for a game, `x-ruya-logo` (16:9, its subject in the middle) exist; the app exports a square PNG icon, best 512x512.
- [ ] The default-language text is English, complete, and the summary is one short line.
- [ ] Every screenshot `<image>` has a `width`, and one is 1920 px or less (see the size rule above).

## Sources

Checked on 2026-11-06 (screenshots, releases, licence and categories: 2026-11-25) against: `services/ruya-store/src/appstream.rs` (which fields are read, `severity` and the age label, `x-ruya-*`, `is_app`, only untranslated text; `MAX_SCREENSHOTS`, `MAX_IMAGE_WIDTH`, `MIN_THUMB_WIDTH`, the release choice, `project_license`, `categories`); `api/dbus/org.ruyaos.Store1.xml` (the record keys); `services/ruya-library/src/flatpak.rs` (`metainfo_value`, `MAX_EXPORT_BYTES`, `declared_systems`), `services/ruya-systems/src/lib.rs` (`declared`, `MAX_DECLARED_SYSTEMS`) and `services/ruya-ids/src/lib.rs` (`valid_system_id`) for `x-ruya-systems` (2026-12-01); `services/ruya-library/src/icons.rs` (which files, in which order) and `services/ruya-play-art` (the `flatpak-icon` limits) for the icon in the Library (2026-12-22); `shell/qml/AppDetailPage.qml` (`controllerText`, `ageText`, `categoryText`, the Information rows), `GameAbout.qml` (notes only with an update) and `ScreenshotRow.qml`/`ScreenshotViewer.qml` (`thumb` and `image`) and `StorePage.qml` (`tile` and `hero` use); `docs/specs/03-services-and-apps.md` sections 4.1, 4.2, 4.5a; `docs/specs/02-shell.md` section 6; `docs/tasks/T-211-parental-controls-service.md` (planned age limit, unrated counts as 18+); `samples/hello-game/data/org.example.HelloGame.metainfo.xml` validated with `appstreamcli` 1.1.3 (`--no-net`, passes; pedantic: capital letters in the id).
