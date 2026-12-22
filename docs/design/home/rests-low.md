# Home rests low (RUY-2100): design notes

**Approved (owner, 2026-12-22: "the designs are approved by me"); not built yet.** Owner, 2026-12-22: "the icons on the homepage have
been lifted up. previously they where at the bottom edge of the screen which left more room for the artwork"; on the
proposal: "Yes, draw it". Boards: the page "Home rests low (RUY-2100)" of the canvas "RuyaOS Home"
(https://claude.ai/artifact/HzokFJaEfYce9iesoK78ig), the `Low-*.dc.html` files here. The rows below go into
`04-design-system.md` 5.7 and `02-shell.md` 1.10 with the build; until then those sections say what is built.

The drawing takes RUY-2099 as done (no type line under the name), so the hero block is title 110, `spaceM`, buttons
84 = **218 u**.

## The choices

| Question | Recommended | Why |
|---|---|---|
| How much of the cover shows at rest | 160 u clear, then the hint shade's fade (88 u): the covers start at y 738, where the old cards did | the upper half of a cover has the picture and mostly the title. Drawn beside it: 96 u (`Low-rest-lower`), 64 u more artwork, but the covers are strips |
| Names at rest | not seen: they lie under the opaque end of the shade or past the screen's edge | the hero says the name of the first cover already; nothing is switched on or off |
| Hint bar | where it is, on the same `HintShade`: opaque behind the words, so they read on any cover | no new part; a cover never shows behind a hint |
| Next row's title at rest | not seen (it lies past the shade); it peeks as today once the rows are up | one row is enough to say "there is more below" |
| The hero while the rows are up | glides up with them, same size, 24 u above the row title as at rest; the artwork behind does not move | hero and rows are one piece, so there is one movement on screen, not two |
| Reduced motion | at once, no glide and no fade | as every scroll of Home |

## Rows for `04` 5.7 (planned)

| Part | Value (1080p design px, times `u`) |
|---|---|
| Two places of the slot | **rest**: `max(shadeTop - 160 - 68, top + 218 + spaceM)`; **rows**: `max(top, shadeTop - rowHeight)`. `shadeTop` is where `HintShade` starts (898 at 1080p and 5 % overscan), `top` is `spaceM` under the top bar (170), 68 is the title pill and its gap, `rowHeight` 442 |
| At 1080p, 5 % overscan | rest: name 428, buttons 562 to 646, row title 670, covers from 738. Rows: name 214, buttons 348 to 432, row title 456, covers 524 to 860, names to 898 (today's place). The step is **214 u** |
| Hero block | always `spaceM` above the first row's title at the slot: it moves with it. Its top is `slot - 242`. On an empty Home it stands at the rest place |
| Hero fade | where the hero would rise above `top` while the rows are up (from 125 % UI size, or more than 7 % overscan at 100 %), it fades to 0 over the same move and comes back with it. This replaces the rule "Room", which moved the rows at large sizes only |
| Card where a whole row still does not fit (150 %, 200 %) | the cover shrinks, 2:3 kept: `floor((shadeTop - rows - 68 - 38) / 1.5)`, at most 224: 198 u at 150 %, 90 u at 200 % |
| Motion | one property 0 to 1 drives the slot, the hero's `y` and its fade: `glideMs` (280), `easeGlide`; pressed again half way, it turns round from where it is |
| Wide artwork | does not move and does not change size |
| Fitted portrait picture (5.4, box art) | at rest from `top` to the hero's bottom, 476 u high; with the rows up it is scaled about its top right corner to 262 u, by a transform, decoded once at the rest size; it fades with the hero where the hero fades |
| Left edge | rows start at x 96 (the safe edge), as everywhere (5.13) |

| Size | Rest: name, row title, covers | Rows: row title, covers | Hero in the rows |
|---|---|---|---|
| 100 %, 5 % overscan (720p and 4K the same) | 428, 670, 738 | 456, 524 | stays |
| 125 % | 223, 465, 533 (of 864) | 251, 319 | fades |
| 200 % | 143, 385, 453 (of 540): only the row title shows, in the fade | 143, 211 | fades |
| 100 %, 10 % overscan | 374, 616, 684 | 402, 470 | fades |

## Rows for `02` 1.10 (planned)

- **At rest and in the rows.** While the focus is on the hero or the top bar, Home rests: the first row lies at the
  bottom edge and shows the top of its covers, the name and the buttons stand just above it. Down into the rows brings
  hero and rows up until the whole row and its names show; Up to Play sends them back. It is the same at every UI size
  and overscan.
- A page, a menu or a game opened from a card leaves the rows up; opened from Play or Details, Home comes back at rest.
  Signing in starts at rest.
- The first row at rest is the row as the player left it: its sideways place is kept.
- When the last row leaves under the focus, the focus goes to Play and Home rests.

## Not settled here

- **200 %:** in the rows the hero is gone and a 90 u cover has room for about five letters of its name, so the focused
  game's full name is not on screen. Today's build has the same gap (the name lies under the hint bar). It needs its own
  answer, with the room rule of RUY-2081.
- The title pill as a focus stop (RUY-1882): it counts as "in the rows".

## For the build

- `HomeColumn` has the slot and `raised`; `raised` becomes "in the rows" at every size, and `heroBlock.y` follows the
  slot instead of `homeTop`. `slotTop` may no longer be derived from the hero, or the two bind in a circle.
- `fitMarginBottom` of the hero art reads `heroBlock.y`: left as it is, the picture is laid out again on every frame of
  the move. Take the rest place, and scale.
