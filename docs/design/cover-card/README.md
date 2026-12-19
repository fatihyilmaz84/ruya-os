# RuyaOS Cover Card (RUY-1951): the art behind the boards

The canvas (https://claude.ai/artifact/Xr55v5t5q4yu1ovhjbzAyn) draws the Games grid on 2:3 covers with **real
box art**. The pictures are publishers' art: they were uploaded to the canvas only (its `/_blob/<id>` URLs in
`Main.dc.html`) and are **not in git**. This list says where each came from, so the same files can be fetched again.
The numbers the builder needs are in `docs/specs/04-design-system.md` section 5.9, not here.

`thumbnails.libretro.com` answered 404 for every path on 2026-12-20 (its index was empty), so the ROM box art was
fetched from the GitHub mirror that `ruya-romfetch` itself asks (`services/ruya-romfetch/src/url.rs`):
`https://raw.githubusercontent.com/libretro-thumbnails/<System, spaces as _>/master/Named_Boxarts/<No-Intro name>.png`
(URL-encoded; `&` in a name is `_` in libretro's file names).

| Board title | System folder | Named_Boxarts file | Size (aspect) | Hue (the ground B's, measured) | Blob id |
|---|---|---|---|---|---|
| The Legend of Zelda: A Link to the Past | `Nintendo_-_Super_Nintendo_Entertainment_System` | `Legend of Zelda, The - A Link to the Past (USA).png` | 512 x 357 (1.43) | 22 | `730e3609...` |
| Super Metroid | same | `Super Metroid (Japan, USA) (En,Ja).png` | 512 x 357 (1.43) | 355 | `ceb84714...` |
| Chrono Trigger | same | `Chrono Trigger (USA).png` | 512 x 364 (1.41) | 13 | `2d609fb2...` |
| Super Mario World | same | `Super Mario World (USA).png` | 512 x 357 (1.43) | 216 | `1e578bf9...` |
| Super Mario Kart | same | `Super Mario Kart (Japan).png` | 283 x 512 (0.55) | 22 | `0bd5e7b8...` |
| Zelda no Densetsu: Kamigami no Triforce | same | `Zelda no Densetsu - Kamigami no Triforce (Japan).png` | 283 x 512 (0.55) | 109 | `7d5bc51c...` |
| Sonic 3 & Knuckles | `Sega_-_Mega_Drive_-_Genesis` | `Sonic _ Knuckles + Sonic The Hedgehog 3 (USA).png` (no `(World)` file exists) | 479 x 680 (0.70) | 357 | `f060c3da...` |
| Streets of Rage 2 | same | `Streets of Rage 2 (USA).png` | 512 x 713 (0.72) | 349 | `65bc890e...` |
| Gunstar Heroes | same | `Gunstar Heroes (USA).png` | 512 x 731 (0.70) | 345 | `40a65942...` |
| Super Mario 64 | `Nintendo_-_Nintendo_64` | `Super Mario 64 (USA).png` | 512 x 357 (1.43) | 356 | `d0359dcc...` |
| The Legend of Zelda: Ocarina of Time | same | `Legend of Zelda, The - Ocarina of Time (USA).png` | 512 x 357 (1.43) | 16 | `a4c4ee0e...` |
| Final Fantasy VII | `Sony_-_PlayStation` | `Final Fantasy VII (USA) (Disc 1).png` | 512 x 512 (1.00) | 186 | `ca3b875d...` |
| Castlevania: Symphony of the Night | same | `Castlevania - Symphony of the Night (USA).png` | 512 x 512 (1.00) | 342 | `34a27117...` |
| Crash Bandicoot | same | `Crash Bandicoot (USA).png` | 512 x 512 (1.00) | 41 | `48656360...` |
| Hades | Steam app 1145360 | `https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/library_600x900_2x.jpg` | 600 x 900 (0.667) | 16 | `57fcd66c...` |
| Hollow Knight | Steam app 367520 | `https://cdn.cloudflare.steamstatic.com/steam/apps/367520/library_600x900_2x.jpg` | 600 x 900 (0.667) | 133 | `02c4429e...` |

The hue is a stand-in for `ArtPalette`'s `glowColor`: the picture shrunk to 32 x 32, each pixel's hue weighted by its
saturation and lightness, averaged as an angle. The shell's own sampling may land a few degrees off; ground B on a
real screen is `ArtPalette`'s.

Looking at the boards without a claude.ai sign-in: the expander and capture scripts of `../home/render.md` work with
two changes (the nested `<dc-import name="Cover">` is expanded with `Cover.dc.html`'s own template and script, and
`/_blob/<id>` is pointed at a local folder holding the files above named by their blob id). The renders contain the
art, so they stay out of git too.
