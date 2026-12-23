# RuyaOS Game Page Artwork (RUY-2141): the pictures and the boards

The canvas (https://claude.ai/artifact/W4usPcbADKRnTdyUXp4kBV) redesigns the game page around the 2:3 cover and the
game's wide artwork. The numbers are in `docs/specs/04-design-system.md` section 5.16, not here. **The owner
chose direction A** (2026-12-22); page 1 keeps the two rejected ones, the other pages draw A.

| Page | Boards |
|---|---|
| 1 The choice: A | `A-*`, `B-*`, `C-*`: wide artwork, only a cover, nothing |
| 2 The whole page | `Whole-*`: each kind of page from top to bottom on one tall board; the dashed line is where the first screen ends |
| 3 On the screen | `Play*`, `Scroll-*`, `Bright*`, `Dark-light` |
| 4 Kinds of games | `Not-installed*`, `Installing`, `Update`, `Running*`, `Rom-*`, `Port*`, `Steam`, `App*`, `Follow-*` |
| 5 Sizes | `Size-*` (125, 150, 200 %, overscan) |
| 6 Way in and background | `Way-in`, `Grounds`, `Main` (the source of every board) |

`Main.dc.html` draws every board from three values: `scene`, `lang` and `theme`. The other boards only set them.
A scene is `<layout>-<game>`, then `@<section>` for a scrolled page and `+<flag>` for a size (`a-star@about+150`) or for the whole
page (`a-star+full`).

**Pictures.** Every game and picture is made up, and drawn by `draw-pictures.py` for these boards; nothing comes from
another project or publisher. `Main.dc.html` names the uploaded copies:

| File | On the canvas |
|---|---|
| `art/starfall-wide.webp` | `/_blob/eec0b6f4d76504c24fcc0fd531429dec` |
| `art/starfall-cover.webp` | `/_blob/35edc8e5bec167015e87662615d6f5e2` |
| `art/starfall-shot1.webp` | `/_blob/cab555f4190322030da495bce94e7f78` |
| `art/starfall-shot2.webp` | `/_blob/5580b019c6000eca3e989ca0867ef4ba` |
| `art/starfall-shot3.webp` | `/_blob/8637316ef1445c4fdbf6a7815b3e6bbf` |
| `art/starfall-shot4.webp` | `/_blob/c49a7839f421515ecf9558db52a0b323` |
| `art/harbor-wide.webp` | `/_blob/07b55ec84ac1fb14c9f2c0f4f318ee87` |
| `art/harbor-cover.webp` | `/_blob/241663d73ceaf1c19e406fdb5c888bed` |
| `art/lumen-wide.webp` | `/_blob/fe8edb2d4eb113179355fd252b929357` |
| `art/lumen-cover.webp` | `/_blob/50d1e1f0bb37c87f3c4c3427ae8b8138` |
| `art/tin-cover.webp` | `/_blob/8426c51f7581d72732327e58a006bf36` |
| `art/moss-cover.webp` | `/_blob/c0ce63ff4a1574ffa88fba8fa7b9a3e2` |
| `art/moss-snap.png` | `/_blob/f310fa413018b7f5db1038b55ef44d1f` |
| `../covers-everywhere/art/i-reel.svg` | `/_blob/603f41c76c39b33695d4bdb723b5bee6` |

To draw them again: `python -I draw-pictures.py <out folder> ../../../shell/kit/fonts`. The boards use the shared
`ds/ruya`, copied from the Covers Everywhere canvas.

**Inspiration.** The owner named RecompLauncher (GPL-3.0) as an example. Only ideas were taken from it (wide artwork at
the top, the cover on its lower edge, one strong button), no code, text or picture.
