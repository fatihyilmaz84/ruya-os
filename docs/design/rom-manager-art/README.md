# ROM Manager artwork (RUY-1857)

The art of the first-party app `org.ruyaos.RomManager` itself (not of the games it manages), drawn to the art slots of
a `.play` package (`docs/developers/play-packages.md`, "Artwork") on the Dreamglass design system. Canvas: "RuyaOS ROM
Manager Art" (the row in `docs/design/README.md`). The pictures are made by `make-art.py`, so the files here and the
canvas hold the same bytes.

| File | Slot | Where it shows | Size and format |
|---|---|---|---|
| `icon.png` | `icon` | The app's tile in Apps, Library rows, toasts, Home | 1024 x 1024 PNG RGBA, full bleed (the shell rounds the corners) |
| `hicolor/<n>x<n>/apps/org.ruyaos.RomManager.png` | (the Flatpak's icon) | `Icon=` of the `.desktop` file | 48, 64, 128, 256, 512 px, same picture |
| `logo-en.png`, `logo-tr.png` | `logo` (one per language) | The title on the Home hero | 320 px high, transparent, light ink, under 4 : 1 |
| `hero.webp` | `hero` | Launch splash, Home hero, 16 : 9 card, page backdrop | 3840 x 2160 lossy WebP |
| `cover.webp` | `cover` | The app's card in the Library grid | 1200 x 1800 lossy WebP, no text |
| `screenshots/*.png` + `screenshots/captions.json` | `screenshots[]` | The app's detail page | 1920 x 1080, three real shots of the app (Systems, Import, Settings); EN and TR captions |
| `usage-contact-sheet.png` | check | The icon in Apps, the hero on the Home card and the launch splash (scrim and logo), the cover in the Library grid | - |
| `icon-contact-sheet.png` | check | The icon at 64, 128 and 256 px on the dark glass backdrop | - |
| `hero-safe-areas.png` | check | The hero with the left third, the bottom quarter and the keep zone marked | - |

## Look

Tokens only (`04` section 3.1, Dreamglass): the Games indigo `#3a5bd9` (`defaultTint`, `tileGames`), `background`
`#05070d`, `text` `#f2f4f8` (the `primaryFill` tile), the other tile accents as quiet tints on the hero and cover, glass
fill, sheen and lit rim as in `04` section 3.6. The type is Inter from `shell/kit/fonts`. The mark is a 2 x 2 library of
tiles with one bright tile arriving (a plain down arrow over a base line, drawn here from strokes): the app imports,
sorts and fixes the library. Nothing on it is a game, a console, a system name or a maker's mark.

## Held back, and what is left open

- The Systems tab with games and the running import are reviewed shots too, but they show console names, game titles
  and a drive label (the test fixture's data), so they are not in `screenshots/`. A screenshot fixture with neutral names
  (follow-on ticket) gives the app its best shots; until then the three shown are the maker-free ones, and the
  Systems one is the empty first run.
- Proposals for the owner: none. No new brand colour (Games indigo and the other tile accents), typeface (Inter) or
  icon set (the arrow is drawn from plain strokes, not a Material glyph).

## Check the files

The importer's own vetting (`services/ruya-play-art`) is run by `vet-art.rs`, a 30-line command line around
`ruya_play_art::vet`. Make a scratch crate outside the repository whose `Cargo.toml` depends on
`ruya-play-art = { path = "<repo>/services/ruya-play-art" }` (with an empty `[workspace]`), copy `services/Cargo.lock`
beside it, put `vet-art.rs` at `src/main.rs`, then:

```text
cargo build --release --offline
vet <out dir> icon=icon.png logo=logo-en.png logo=logo-tr.png hero=hero.webp cover=cover.webp shot0=screenshots/<file>.png ...
```

Every slot must print `OK`; an `art.*` code is a refusal. The output directory then holds the canonical files the
console would write (`icon-512.webp`, `hero-2160.webp`, `card-540.webp`, `cover-900.webp`, `logo.webp`,
`screenshot-<n>-1080.webp`).

## Rebuild

`python docs/design/rom-manager-art/make-art.py` (Python with Pillow and numpy; it is deterministic). The screenshots
are not drawn: they are the reviewed shots of the real app (`dev.ps1 shots -App rom-manager`, `output\shell-shots\review`)
copied to 1920 x 1080 by the same script when the source folder is given: `python make-art.py --shots <review folder>`.
