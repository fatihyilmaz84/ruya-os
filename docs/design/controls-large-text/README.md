# Controls pages at large text

Boards for RUY-2499 (2026-12-30): Buttons and sticks, Remap buttons, a stick's page and a controller's page when the text is large.
**Drawn, not built.** The lead decided the rule on the ticket (2026-12-29); what the boards add is marked "drawn here" below. The numbers and
the words are in `04-design-system.md` 5.20. This folder is **repo only**.

`Main.dc.html` draws every state (props `state`, `lang`, `size`, `edge` 5 or 10, `wide` 1920 or 1440). Board names: `-tr` Turkish, `-125`,
`-150`, `-200` the UI size, `-720` a 1280 x 720 screen, `-edge` the largest screen edge (10 %), `-43` a 4:3 screen; no suffix is English at
100 %. The strip under a screen is not part of the design. A 720p and a 1080p screen have the same layout: `u` follows the height.

- `node render.js <png folder> [board ...]` makes pictures and names every text that is cut, overlaps, leaves its row or stands under the
  hint band (exit code 1). `node make-boards.js` writes the boards and `canvas.json` again.

| Page | Boards |
|---|---|
| 1 Buttons and sticks | `Buttons` (100 %: as today), `Buttons-other` (two lines, a note under the row), `Buttons-layout` (the glyph note), `Buttons-low`, `Buttons-edge`, `Buttons-edge-note` (a note as a stop) |
| 2 Remap buttons | `Remap`, `Remap-low` (long names) |
| 3 A stick | `Stick` (100 %: as today), `Stick-anti`, `Stick-curve`, `Stick-invert`, `Stick-none` (no controller), `Stick-edge`, `Stick-narrow` |
| 4 A controller's page | `Pad`, `Pad-layout`, `Pad-low` (what it can do) |

## Decisions

| Decided | Why |
|---|---|
| The column stays while the pane beside it gets 480 u, else it is not drawn (lead) | One rule by the width that is left. At 16:9 it stays to 150 % and goes at 200 % |
| What the column said is a note, first in the pane (lead); on a controller's page the facts in one line (drawn here) | Which game, whose profile and the battery stay readable |
| A column that is taller than the pane is drawn without its silhouette (drawn here) | At 150 % a controller's facts ran under the hint bar. The picture says least |
| The stick's big preview also needs its height, 556 u (drawn here) | At 125 % the pane is 490 u high: the legend would be cut. The small square comes then, and the rows get more width |
| The small square is `min(240, pane height)`, with the readout at its right, not under it (drawn here) | At 200 % the pane is 199 u high, 145 u at the largest screen edge: 200 u and a line under it do not fit. On the TV it is about as big as the plot at 100 % |
| Where the rows would get less than 480 u there is no square: the readout is one line over the rows (drawn here; **the lead's text put the square above**) | It happens only on a screen narrower than 16:9 at 200 %. There the pane is 199 u high at most: a square and one row do not fit under each other |
| No controller: the zones and the curve stay, without ring, dot and readout; the sentence is the first note (drawn here) | The rows still work, so what they change must still be seen |
| A row whose name and value do not fit side by side: a choice, a toggle and a remap row take two lines (112 u), a page or fact row puts its value under its name (84 u) (drawn here) | Nothing is cut and nothing overlaps. By the measured width, so a language that fits keeps one line |
| A slider with too little room: the number beside the name, the track beside the detail, still 84 u (drawn here) | Two rows stay on the screen, and "Anti dead zone" keeps its explanation |
| In a pane under 284 u the next row peeks, cut (drawn here; the `nextPeeks` of the sheets) | With one or two rows on the screen nothing else says that there is more |
| A note is seen with its row; where both do not fit, the note is a stop of its own (drawn here) | Otherwise nobody with a wide screen edge could read it. It never stands on top by accident |

## Measured

Inter from `shell/kit/fonts`, in u: "Uygulandığı kontrolcüler" 345, "PlayStation kontrolcüleri" 343 (with the arrows 868 in 864: two lines), "Yukarı ve
aşağıyı ters çevir" 380, "Skips a game's dead zone" 298 at `typeCaption` (the longest detail), "Response curve" 229, "Aggressive" 159, "Çıkış" 55
at `typeCaption`, "Henüz desteklenmiyor" 318, "Sağ çubuğa basma" 277 DemiBold.

## Not checked

The boards are drawn in Chrome, not by Qt; the real wrap can differ by a pixel. `RemapCapture` and the import picker are not drawn.
