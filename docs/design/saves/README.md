# The Saves app and its slot picker

Boards for RUY-2206 (2026-12-23), for the build tickets RUY-2209 (`SlotPicker`), RUY-147 (the app), RUY-2211 (the
shell's cards) and RUY-2212 (restore, delete, close). **Nothing here is built.** The lead
agrees with the proposals P1 to P12 after the UX and design reviews (2026-12-23); **the owner still looks, their word wins.** Content, copy and rules are in `docs/specs/08-saves.md` §6, the numbers in
`docs/specs/04-design-system.md` §5.17; this file lists the boards, the focus, and where they leave the spec that was
accepted on 2026-12-23.

This folder is **repo only**: it is on no canvas on claude.ai. The games, apps and pictures are invented; the pictures
are drawn by `make-art.js`.

## Boards

`Main.dc.html` draws every state (props `state`, `lang` en or tr, `size` 100, 150 or 200, `theme`). Each other board is
one state: `-tr` is Turkish, `-720` a 1280 x 720 screen, `-150` and `-200` the UI size, `-daylight` and `-ember` a theme.
The strip under each screen is not part of the design: it says what the board is, where it leaves the spec, the
**focus** order (1 is where it starts) and what **B** does.

- `node render.js <png folder> [board ...]` makes pictures (headless Chrome, the kit's fonts, no network).
- `node make-boards.js` writes the boards and `canvas.json` again from its list.

| Page | Boards |
|---|---|
| 1 Games | `Games`, `-one`, `-long`, `-empty`, `-loading`, `-failed` |
| 2 A game | `Game`, `-card` and `-states` (focus further down), `-nopicture`, `-damaged`, `-running`, `-leftout`, `-long` (long names), `-deleted` (the undo line), `-deleted-long`, `-kept`, `-working`, `-restored`, `-nospace`; `Block`, `-versions`, `-emulator`, `-large`, `-none` |
| 3 Older versions | `Versions` (focus on a deleted save, they stand first), `-down`, `-one` (of one save), `-empty`, `-only` (a game with nothing else) |
| 4 Sheets and confirms | `Sheet-save`, `-state`, `-damaged`, `-version`, `-kept`, `-block`, `-crash`, `-lost`; `Confirm-restore`, `-game` and `-block` (one block: a game's, an emulator's), `-one`; the shell's `Shell-close`, `Shell-delete`, `Shell-delete-lost` |
| 5 SlotPicker | `Picker-save`, `-save-over`, `-save-first`, `-delete` (its own question); `Picker-load`, `-load-unfit`, `-load-nopicture`, `-load-none`; `Picker-browse` |
| 6 As the spec says | `Spec-page` (P4), `Spec-words` (P6), `Spec-undo` (P8), to compare |

## Focus and Back

| State | Focus starts on | B |
|---|---|---|
| Games | the first row; coming back, the game's row | nothing (P11); Guide leaves the app |
| Games, loading or empty | the page itself, no ring | nothing |
| Games, failed | Try again | nothing |
| A game with slots | the newest save. Up from the first row: Older versions, Right: Keep a copy now. Down from the last row of Saves: Save states | Games, on this game's row |
| The same at 200 % | Older versions, so the title is seen | the same |
| A game with nothing but versions | the first row | the same |
| A game as one block | Keep a copy now (dimmed when too large). Down: the older versions | the same |
| After Delete | the card that took its place, else the one before, else Older versions | the same; the line goes with the page, with the app (Guide) and when the list changes |
| After Restore | the newest save | the same |
| Older versions | the first row: deleted saves stand first, then the versions, each newest first | the game's page, on Older versions |
| Older versions of one save | the newest | the game's page, on that save |
| Older versions, none yet | the page itself, no ring | as above |
| Sheet of a save | Older versions of this save. Right: Delete | closes it, focus on what opened it |
| Sheet of a version | Restore this version. Right: Keep or Don't keep, then Delete… | the same |
| Sheet of a deleted save | Restore. Right: Keep, then Delete… | the same |
| Restore confirms | Cancel. Right: Restore | is Cancel: back to the sheet, focus on its Restore button |
| Shell: `close-game` | Cancel. Right: Close game | is Cancel, the sheet is still there |
| Shell: `delete-version` | Cancel. Right: Delete | is Cancel, focus on Delete… |
| `SlotPicker` `save` | New save | the game's |
| `SlotPicker` `load` | the newest that fits; a dimmed or damaged card takes the focus too | the game's |
| `SlotPicker` deleting, `save` and `load` | Cancel. Right: Delete, then the card that took its place | is Cancel, focus on the card |
| `SlotPicker` `browse` | the owner of the picker says | the owner's |

## Where the boards leave the accepted spec

Each is a proposal, marked on its boards, with the reason. P4, P6 and P8 have a board of the spec's own way.

| # | The spec said | The boards | Why |
|---|---|---|---|
| P1 | The first page is titled "Games" | "Saves" | The console already has a Games section; the player opened Saves |
| P2 | Last line of the list, not focusable: "Older versions use 1.2 GB." | "Older versions: 1.2 GB" at the top right, left out at 200 % | A line no focus reaches is never scrolled into view in a long list. The ROM Manager shows its size there |
| P3 | Value "Running" or "Not installed" in place of the date | "(running)" or "Not installed" in the detail beside the app; the value stays the date | `running` is a fact of the app: with an emulator, every one of its games would say Running |
| P4 | Older versions and Keep a copy now under all cards | Two buttons at the top; Older versions is a page of its own | 26 presses down in a game with 100 saves |
| P5 | Restoring always goes through a whole version | From a save's sheet, "Older versions of this save" lists that save's versions, and only it goes back | "Get this one save back" is the common wish. `Restore(version, slots)` can do it already |
| P6 | "Go back" and "Put back" | "Restore" for both | "Go back" is what B does on every screen |
| P7 | The app asks "Close Lanternfall first", then the shell's card asks again | The shell's card only, and it names the app that runs | Two questions for one act. The app knows that Snes Player runs, not which of its games |
| P8 | "Deleted. Undo" on the page | A line above the hints that names the save; the Menu button undoes from anywhere on the page | As a row it moves every card, and the player has to walk to it |
| P9 | A card's line: progress, then date | Date first. Without a title the date is the title | The date is what tells saves apart, and the end of the line is what gets cut |
| P10 | "This game does not tell Ruya about single saves." and the app's name before every detail | "This game keeps all its saves in one piece. They are kept and restored together."; no second name when title and app are the same | It says what it means for the player |
| P11 | Back leaves the app | Back does nothing on the first page | `04` §5.6: Back never quits an app. So the empty and loading pages have no hints |
| P12 | Loading: title only | "Loading…" | `04` §5, the loading line |

## Changed after the reviews (2026-12-23)

The restore questions say how much goes back; the picker asks before it deletes; Undo is not offered for a kept copy;
the undo line is at most 1200 wide, cuts only the name (30 characters), and the page ends 88 higher while it shows;
deleted saves stand first; B on a question returns to the sheet; in Turkish Keep, Kept and Don't keep are Koru,
Korunuyor and Korumayı bırak ("Saklanıyor" read as "being saved"; **the owner's glance decides**). The Menu button's
one named act is a rule of `02-shell.md` §1.7 now.

## Open for the build tickets

- **"Go back to that day" and newer saves.** `Restore` leaves a slot alone that the version does not have (`08` §3.4),
  so a save made in a new slot after that day stays. The question does not say so; it loses nothing.
- **A card's name over any picture (RUY-2209).** The caption fade of `headlineCaption` (150 high) was made for drawn
  art. Over a very dark picture in Daylight, or a very light one in the dark themes, the upper part of the name falls
  under 3:1 by calculation (see `Picker-load-daylight`, "Boss door"). The build measures it with a black and a white
  picture and makes the fade of the slot card stronger if it fails (§8: a `design:` commit).

- **A damaged slot.** `ruya_saves_list` reads no data, so it cannot know. Only the game knows, after a read answered
  `-EBADMSG`. `SlotPicker` therefore takes a `damaged` role from its owner (RUY-2209); the app needs the fact from the
  agent, which checks sums when it makes a version (RUY-147 with SV-5: `ListSlots` has to carry it).
- **A block has no Delete** in the first round. The data of a block whose app is gone can only be removed when Start
  fresh is built (RUY-1237).
- **A deleted save whose slot the game filled again.** Restore would replace the new one, so the one-save confirm comes
  first. `ListVersions` with `ListSlots` is enough to see it.
- **Room for later rounds.** At 100 % the band of a tab bar (y 54, 92 high) stays empty for the USB page. "Copy to…"
  has room in the sheets as a further button.
