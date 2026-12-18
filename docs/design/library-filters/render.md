# How the PNG renders in `png/` were made (RUY-934)

The PNGs are **local approximations** of the boards, not the Claude Design runtime (a claude.ai canvas needs the
owner's sign-in). They exist so the boards can be looked at in the repository. Where a PNG and the runtime differ, the
canvas is right. Nothing in the `.dc.html` files or in `04-design-system.md` was changed to make a render work.

The method, the tools and the three scripts (`render-boards.js`, `capture.js`, `optimize.py`) are **the ones in
[`../home/render.md`](../home/render.md), used unchanged**; only the folder differs. `Main.dc.html` here has the same
shape as Home's (a `<helmet>`, one template with `<sc-for>`, `<sc-if>` and `{{dotted.path}}` holes, one `Component`
class), so the expander needs nothing new.

## Steps (working folder `docs/design/library-filters`, scratch folder `<work>` outside the repository)

1. Save the three scripts from `../home/render.md` as `<work>/render-boards.js`, `<work>/capture.js` and
   `<work>/optimize.py`.
2. `node <work>/render-boards.js docs/design/library-filters <work>/boards` (55 boards; `Main` is not a board).
3. `node <work>/capture.js <work>/boards <work>/png` (1920x1080 for a 1080p board, 1280x720 for a `-720` one; about two
   minutes).
4. `python -I <work>/optimize.py <work>/png docs/design/library-filters/png 256`. Every PNG is under 330 KB (the largest
   is `Result-empty.png`, 323 KB).
5. Read the PNGs: the focus ring, the hint bar, the Turkish text on the `-tr` boards, the chips and the cut-off
   cards behind the sheet (a card or chip under the sheet is meant to be hidden by it).

## How faithful they are

- The filters, sort, card sizes, columns, chips (including the "+N more" fold) and the sheet's rows are computed by
  `Main.dc.html`'s own script from the same numbers 04 section 5.8 states, so the boards and the spec agree. The widths of
  the chips are the browser's own (the fold decision uses an estimate of 16.5 u per character, which a builder replaces
  with the real text width).
- Not reproduced: the real runtime, the glass blur and the liquid look (a flat translucent fill stands in), the fonts'
  hinting. The Material Symbols and Inter faces are the ones the boards ask for; `tune`, `search`, `filter_list` and `sort` are **not** in the
  shell's icon subset yet (04 section 5.8 lists them as planned).
- The library behind the boards is invented (game names, systems, 60+ systems for the long list).
