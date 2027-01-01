# Design canvases (Claude Design sources)

The owner's design canvases live on claude.ai (private to the owner). This
folder keeps a **versioned copy of their sources**, so a design is in the
git history and not only on a website. Each folder is one canvas.

The `.dc.html` files are Claude Design canvas sources. They render only
inside the Claude Design runtime on claude.ai; the copy here is the
versioned source and the history, **not a viewer**. Builders and reviewers do
not need to open anything here: the numbers (sizes in `u`, tokens, copy in EN
and TR, focus order, what Back does) are in `docs/specs/04-design-system.md`
and in the ticket (`docs/LEAD.md` section 5, "Design first").

## What each folder is

The version id is from `get_artifact` at export time; its first part is a Unix
time, which gives the date in the last column. Counts are files without the
shared `ds/` folder.

| Folder | Canvas title | claude.ai URL | Version at export | Files | Used by |
|---|---|---|---|---|---|
| `options-menu/` | RuyaOS Options Menu | https://claude.ai/artifact/WDt3LC8VJ2XYjfbZ8ZX2DB | `1794591414-b72d` (2026-11-13) | 24 | `02-shell.md` 1.7 |
| `game-page/` | RuyaOS Game Page | https://claude.ai/artifact/Q2kou8fr7N5tBTWZUJjEUc | `1794596951-c3ad` (2026-11-13) | 39 | `02-shell.md` 1.8 |
| `game-page-artwork/` | RuyaOS Game Page Artwork | https://claude.ai/artifact/W4usPcbADKRnTdyUXp4kBV | `1797955392-01ee` (2026-12-22) | 74 | `02-shell.md` 1.8 (Target), `04-design-system.md` 5.16 (the game page with the 2:3 cover and the game's artwork behind it, RUY-2141); approved direction A, not built; its README lists the pictures |
| `controller-menus-ux/` | RuyaOS Controller Menus UX | https://claude.ai/artifact/29fsicoagE4BvtxL2yvEd7 | `1794681512-37f0` (2026-11-14) | 45 | `02-shell.md` 1.2 (controller menus bullet) |
| `controller-ownership/` | RuyaOS Controller Ownership | https://claude.ai/artifact/VWCR9PAMvizUMN4iXSaJ1Y | `1794681511-7789` (2026-11-14) | 21 | `04-design-system.md` 5.3 (stale-boards note) |
| `play-packages/` | RuyaOS Play Packages | https://claude.ai/artifact/SSS7j1ShDEvknxwiv1xsSj | `1795427768-eba6` (2026-11-23) | 21 | `04-design-system.md` 5.4 |
| `downloads-and-tray/` | RuyaOS Downloads & Tray | https://claude.ai/artifact/UpNJRMUT4jW3JcHkEoPEVa | `1795474864-6106` (2026-11-23) | 32 | `04-design-system.md` 5.5 (the flat tray; its Downloads boards are replaced by `downloads-and-notifications/`) |
| `downloads-and-notifications/` | RuyaOS Downloads and Notifications | https://claude.ai/artifact/3L2oTPyT94mMaN1ycdnKdH | `1797953423-e462` (2026-12-22) | 170 | `02-shell.md` 1.6 and 1.7, `04-design-system.md` 5.5 and 5.11 (the Downloads page, its pill, row and Hub tab, RUY-2019; the Notifications page, its row and Hub tab, RUY-2020); all pictures are drawn stand-ins |
| `apps-and-rom-manager/` | RuyaOS Apps & ROM Manager | https://claude.ai/artifact/4xDULZ7GDDrLAZUjpAmz7D | `1795476573-d805` (2026-11-23) | 70 | `04-design-system.md` 5.6 (the Apps section, Play with; the ROM Manager in its first design) |
| `rom-manager/` | RuyaOS ROM Manager | https://claude.ai/artifact/LaWitSmKRxzRk3P34jinvY | `1796587176-5535` (2026-12-06) | 64 | `04-design-system.md` 5.6 (ROM Manager, redrawn by RUY-1403) |
| `rom-door/` | RuyaOS ROM Door | https://claude.ai/artifact/6Tqfesk9SsMpdrFp6VnVUb | `1797236476-1109` (2026-12-14) | 66 | `04-design-system.md` 5.6 (the ROM door's shell surfaces, RUY-1367; the import sheet's "Needs a system" group, RUY-1740) |
| `rom-manager-art/` | RuyaOS ROM Manager Art | https://claude.ai/artifact/JsacQM8mQ5owrs5jAErffw | `1797536933-c7e2` (2026-12-17) | 26 | `04-design-system.md` 5.6 (the app's own artwork, RUY-1857); also holds the real image files and `make-art.py` |
| `home/` | RuyaOS Home | https://claude.ai/artifact/HzokFJaEfYce9iesoK78ig | `1797940038-f942` (2026-12-22) | 65 | `02-shell.md` 1.10, `04-design-system.md` 5.7 (Home rows, pin, reorder, Settings > Home, RUY-932); the page "Home rests low" (`Low-*`, RUY-2100) waits for the owner, its numbers are in `home/rests-low.md` |
| `library-filters/` | RuyaOS Library Filters | https://claude.ai/artifact/TDdaSmkyuertsbopwKxbH3 | `1797605032-cf68` (2026-12-18) | 45 | `02-shell.md` 1.11, `04-design-system.md` 5.8 (Search, Filter and Sort & view, chip bar, sheets, card sizes, empty result, RUY-934) |
| `cover-card/` | RuyaOS Cover Card | https://claude.ai/artifact/Xr55v5t5q4yu1ovhjbzAyn | `1797725655-ee4b` (2026-12-20) | 28 | `04-design-system.md` 5.9 (the 2:3 Cover card and the cover grid of Games, RUY-1951); its README lists the art's sources (the pictures are uploads to the canvas, not in git) |
| `library-needs-copy/` | RuyaOS Library Needs Copy | https://claude.ai/artifact/RhBbEcZeWi2wnSUjWdPJ9r | `1797800320-df03` (2026-12-20) | 18 | `04-design-system.md` 5.10 (a `.play` port's "Needs your copy", the Your copy section and the port <-> ROM link, RUY-1938) |
| `rom-import-results/` | RuyaOS ROM Import Results | repo only | 2026-12-23 | 91 | `04-design-system.md` 5.6 (the result of an import, files that need a system, a copy of a game you have; RUY-2058, RUY-1872, RUY-2086); its own `README.md` and `render.js` |
| `saves/` | RuyaOS Saves | repo only | 2026-12-23 | 193 | `04-design-system.md` 5.17, `08-saves.md` 6 (the Saves app, its sheets and confirms, the shell's two cards and `SlotPicker`, RUY-2206); accepted by the lead for the owner, not built; its own `README.md`, `make-boards.js` and `render.js`; all pictures are drawn stand-ins |
| `rom-drives/` | RuyaOS Games on a Drive | repo only | 2026-12-25 | 63 | `04-design-system.md` 5.18, `02-shell.md` 1.12 (games on a USB or second drive: Settings > Storage, the add, remove and move cards, the ROM Manager, eject and unplug, RUY-2240); approved by the owner 2026-12-25, not built; its own `README.md`, `make-boards.js` and `render.js`; all pictures are drawn stand-ins |
| `storage-drives/` | RuyaOS Storage Drives | repo only | 2026-12-27 | 190 | `04-design-system.md` 5.18 and `02-shell.md` 1.12 come after approval (a second drive inside the console: setting it up, "Install to", a missing or failing drive, stop using one, RUY-2388, ADR-071); a proposal, not approved, not built; shares the erase card with RUY-57; its own `README.md`, `make-boards.js` and `render.js`; all pictures are drawn stand-ins |
| `settings-actions-and-popups/` | RuyaOS Settings Actions & Popups | https://claude.ai/artifact/1KFgt5wdiFsgHZGwpBTTPt | `1797953395-34f8` (2026-12-22) | 68 | `04-design-system.md` 5.15 (an action's status at the right end, RUY-2104; flows in a popup and Add profile, RUY-2105); approved by the owner 2026-12-22; links the same `ds/ruya` |
| `hub/` | RuyaOS Ruya Hub | https://claude.ai/artifact/TLjyhgnubspkk4CxLcm1Ls | `1797895751-2ca2` (2026-12-22) | 72 | `02-shell.md` 1.6 (Target), `04-design-system.md` 5.11 (the Hub with tabs; `Map.dc.html` is the navigation map of Performance, Downloads and Notifications, RUY-2017) |
| `covers-everywhere/` | RuyaOS Covers Everywhere | https://claude.ai/artifact/VhK5jxr2Npt1Bmf6XxX8dy | `1797927858-257f` (2026-12-22) | 36 | `04-design-system.md` 5.13 (2:3 covers on Apps, the Store, search and the ROM Manager; an app without a cover, RUY-2081); its README says what the pictures are |
| `performance-overlay/` | RuyaOS Performance Overlay | https://claude.ai/artifact/JfeoN5van56PBrxh3orAQw | `1797895235-a566` (2026-12-22) | 46 | `02-shell.md` 1.6 (Target: the performance overlay in levels), `04-design-system.md` 5.12 (Off, FPS only, Compact, Detailed; the frame time graph; `Numbers.dc.html` says which numbers are real today, RUY-2018) |
| `power-card/` | RuyaOS Power Card | https://claude.ai/artifact/V2gPSKW3Wdh6csGAan9Fc1 | `1797944187-be6a` (2026-12-22) | 43 | `02-shell.md` 1.4b, `04-design-system.md` 5.14 (holding Guide: the ring, the power card, its question; `Timing.dc.html` compares press and release and shows when controllers switch themselves off, RUY-2090); approved, not built |
| `profile-look/` | RuyaOS Your Profile | https://claude.ai/artifact/6MToS2wYA3ApYWKeL1xEyj | `1798326690-8809` (2026-12-27) | 56 | `02-shell.md` 1.13, `04-design-system.md` 5.19 (Edit profile, the avatar and colour sheet, a new profile, where the look shows, the guest, RUY-2353); approved by the owner 2026-12-27, not built; the avatars are placeholders; its own `README.md`, `make-boards.js` and `render.js` |
| `controls-large-text/` | Controls pages at large text | repo only | 2026-12-30 | 56 | `04-design-system.md` 5.20 (the rule for a page with a left column, the stick's small preview, rows and notes in a narrow or low pane, RUY-2499); drawn, not built; its own `README.md`, `make-boards.js` and `render.js` (which also names cut and overlapping texts) |
| `whos-playing-large-text/` | Who's playing? at large text | repo only | 2026-12-30 | 37 | `04-design-system.md` 5.21 (the tight column and the compact confirm card, RUY-2506); drawn, not built; its own `README.md`, `make-boards.js` and `render.js` |
| `game-library-app/` | RuyaOS Game Library App | https://claude.ai/artifact/BmcY3y4FbuhNCcP9NDJLBp | `1798814264-0e99` (2027-01-01) | 122 | `04-design-system.md` 5.22 (the app for the player’s Epic Games library, its QR code, how an installed game looks on the console, RUY-2568); the owner chose the name; not built; its own `README.md`, `make-boards.js` and `render.js`; all pictures are drawn stand-ins |

In every folder: `Main.dc.html` is the canvas itself (the components and
states), the other `*.dc.html` files are one frame each (`-720` is the 720p
frame, `-tr` the Turkish one), and `canvas.json` is the board layout.

`ds/ruya/` is the RuyaOS design-system export that every canvas is built on:
`tokens.json` and `components/bundle.css`. All eight older canvases carried the
same two files (same sha256), so they are stored once here and not eight
times; `rom-door/`, `rom-manager-art/`, `home/`, `library-filters/`, `library-needs-copy/`, `rom-import-results/`, `saves/`, `rom-drives/`, `storage-drives/`, `hub/`, `performance-overlay/`, `downloads-and-notifications/`, `covers-everywhere/`, `power-card/`, `profile-look/` and `game-library-app/` link the same `ds/ruya` (its `tokens.json` and `bundle.css`
were copied from the ROM Manager canvas).

`rom-manager-art/` is the one folder that also holds **the art itself** (the PNG and WebP files, the Flatpak icon
sizes, the screenshots, `make-art.py` that draws them, `vet-art.rs` that vets them with the importer): its README
lists each file. Its `.dc.html` boards show the same pictures, uploaded to the canvas.

**`cover-card/` holds no pictures.** Its boards draw real libretro box art and Steam covers, uploaded to the canvas only (publishers' art, never in git, and so no `png/` renders either); `cover-card/README.md` lists each picture's source URL, so a later session can fetch the same files to look at the boards locally.

**`home/png/` (PNG renders).** One PNG per board of `home/` (63: 1920x1080 for a 1080p board, 1280x720 for a
`-720` one, `Overview.png` and `Low-motion.png` 3008x700; named like the board, `-tr` kept), so the boards can be looked at without a
claude.ai sign-in. They are **local approximations**, not the Claude Design runtime: a small script expands each
board's `Main` import with `Main.dc.html`'s own template and script into a static page (same `bundle.css`, same
fonts), headless Chrome takes the screenshot, and the PNGs are reduced to 256 colours (160 for `Empty-home.png` and `Low-rest-empty.png`)
with dithering to stay under 400 KB, so very smooth glows can show faint banding. Fonts come from Google Fonts at
render time. The steps and the three scripts are in `home/render.md`; `library-filters/png/` (43 PNGs, same method, `library-filters/render.md`) was made the same way. If a board in the runtime and its PNG
differ, the canvas is right.

## What is not copied

- The artifact type's own files (`app.js`, `app.css`, `dc-runtime.js`,
  `i18n/`, `thumbnail/`, `SKILL.md`, `reference/` and so on, about 6 MB per
  artifact) and the type's `index.html`: they are not ours.
- **No third-party fonts.** `ds/ruya/fonts/` (Inter, Material Symbols
  Rounded) is left out; the shell already ships its fonts (see `04`, section
  on typography and icons).
- Nothing was left out as generated noise: every `project/` file of the
  eight canvases except the fonts is here, and all of it passes
  `scripts/lint-text.ps1` (UTF-8, no tabs, no control characters; the
  claude.ai export used CRLF, the repo copies are LF).

## How to refresh a canvas

Do this in the same commit as the 04 update for the change
(`docs/LEAD.md` section 5). It needs the claude.ai artifact tools
(`get_artifact`, `list_files`, `read_file` of the `claude-artifacts` server);
a session without them asks the lead.

1. `get_artifact` with the canvas URL. Note the `slug` and the `version`.
2. `list_files` with the slug. Export only what is under `project/`:
   every `*.dc.html`, `canvas.json` and, if it changed, `ds/ruya/tokens.json`
   and `ds/ruya/components/bundle.css`. Skip every file marked `of_type`,
   `index.html`, `SKILL.md` and `project/ds/ruya/fonts/*`.
3. `read_file` with `paths` (up to 32 per call). The client saves the files
   to disk; copy each into `docs/design/<name>/` keeping its path under
   `project/` (for example `project/Rm-game.dc.html` becomes
   `docs/design/rom-manager/Rm-game.dc.html`). Delete the frames the canvas
   no longer has, so the folder equals the canvas.
4. Normalise line endings to LF (the export has CRLF; `.gitattributes` makes
   git do it too, but the lint reads the working copy).
5. Update this table (version id, file count) and the canvas link in the spec
   if the URL changed.
6. `.\scripts\dev.ps1 docs` must end with `ALL GREEN`, then commit.

A new canvas gets a new folder (lowercase kebab name from its title) and a
row above. A folder that was drawn in the repo and is on no canvas has `repo only`
in the URL column and no URL; when it gets a canvas, the URL takes its place.

`scripts/lint-design-exports.ps1` (in `dev.ps1 docs` and `test`, and in CI)
keeps this honest: it fails when a `claude.ai/artifact/<id>` URL in
`docs/specs/*.md` has no row in the table, when a row's folder is missing or
has no `canvas.json` or no `.dc.html` file, or when a folder here (apart from
`ds/`) has no row.
