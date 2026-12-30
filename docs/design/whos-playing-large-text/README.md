# Who's playing? at large text

Boards for RUY-2506 (2026-12-30): the question a new controller asks, and its confirm step, when the text is large. The
numbers are in `04-design-system.md` 5.21. This folder is **repo only**; the people are invented and are letters on a colour.

`Main.dc.html` draws every state (props `state`, `lang`, `size`, `edge` 5 or 10). Board names: `-tr` Turkish, `-125`, `-150`, `-200` the UI
size, `-720` a 1280 x 720 screen, `-edge` the largest screen edge (10 %); no suffix is English at 100 %, which is as today. The strip under a
screen is not part of the design. A 720p and a 1080p screen have the same layout: `u` follows the height.

- `node render.js <png folder> [board ...]` makes pictures and names every text that is cut, overlaps or stands under the hint band (exit
  code 1). `node make-boards.js` writes the boards and `canvas.json` again.

| Page | Boards |
|---|---|
| 1 The question | `First`, `Not-now` (the button has the focus), `Many` (eight profiles and Guest; there is no limit), `Guest`, `Game` (over a game), `Wake` (after sleep) |
| 2 Join or Switch, Move | `Confirm`, `Move`, both with a long name |

## Decisions

| Decided | Why |
|---|---|
| The column as built is 717 u high; where that does not fit between the safe edge and the hint band there is a **tight** column | By the room, not by a text size. 100 % is unchanged at every screen edge; 125 % misses by 3 u |
| First the gaps and the title give way, then the disc (200 down to 120), then the button's own line, then the disc again (148 at 200 %, 94 at the largest edge) | The names, the pad and the question are what must be read. A 148 u disc at 200 % is larger on the TV than 200 u at 100 % |
| At 200 % Not now takes the place of the detail line while it has the focus | B is Not now on every card and the hint bar says so. The detail is empty then, so nothing is lost and nothing scrolls |
| No scrolling of the page; only the row of cards scrolls, as today | The question and the controller's name stay in view while a person looks for their card |
| Cards 200 u wide, 16 u apart | Three profiles and Guest fit whole at 200 % (5 % edge). Where the cards do not all fit, the row is a whole number of cards with the next ones dimmed at each side (04 §5.21); the boards do not draw that |
| A card that is not whole is dimmed (`peekOpacity`) | The scroll cue of every row list |
| The name at `typeBody`; the PIN badge stands 24 u past the disc | A 94 u disc would lie half under it |
| The detail line at `typeCaption`, two lines | "Şu an Xbox Wireless Controller üzerinde. Seçerseniz ..." is 930 to 1035 u long; today it is cut |
| The Paused pill is not drawn beside a tight column | They would lie on each other. The next step says that games are paused and kept |
| Confirm: the compact Dialog card, the disc (48 u) beside the title, no pad line | The pad was named one step before. What Join and Switch do must stay whole |

## Not checked

The boards are drawn in Chrome, not by Qt. The PIN step is not drawn: the PIN pad fits itself (04 5.15). A name of 30 wide letters on the
confirm step at 200 % and the largest edge can need a fourth line: the card's own `cardScale` makes it smaller then (0.96 on `Confirm-tr-edge-200`).
