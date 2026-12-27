# Your profile

Boards for RUY-2353: how a person makes their profile their own. **Approved by the owner on 2026-12-27; nothing here is
built yet.** The numbers, focus rules and copy are in `04-design-system.md` 5.19, the behaviour in `02-shell.md` 1.13.

`Main.dc.html` draws every state (props `state`, `lang`, `theme`, `ui`). Each other board is one state: `-tr` is Turkish,
`-720` a 1280 x 720 screen, `-150` and `-200` the UI size, `-daylight` the light theme. **The avatars are placeholders**
(glyphs of Material Symbols); the real set is RUY-2354. The people are invented.

- `node render.js <png folder> [board ...]` makes pictures (headless Chrome; the icon font comes from Google Fonts).
- `node make-boards.js` writes the boards and `canvas.json` again from its list.

| Page | Boards |
|---|---|
| 1 Edit profile | `Edit`, `Edit-other` (an admin edits Ada), `Mine` and `Managed` (the ways in), `Player-name`, `Name-taken`, `Edit-big` |
| 2 Avatar and colour | `Look`, `Look-colour`, `Look-other`, `Look-big`; `Look-photo` is later, not now |
| 3 A new profile | `Add`, `Add-empty`, `Add-look`, `Add-big`; `Setup`, `Setup-empty` |
| 4 Where it shows | `Picker`, `Whos`, `Home`, `Toasts`, `Sizes` |
| 5 Words | `Words`, `Words-rest` |

## The owner's answers (2026-12-27)

| Question | Answer |
|---|---|
| The canvas: one page, one sheet for avatar and colour, the letter first, ten new colours | Approved |
| A PIN to change a name, an avatar or a colour? | No, also not for an admin who edits somebody else |
| Ask the player name in Add profile? | No; it is in Edit profile |
| The guest's look | A grey person everywhere, not changeable |
