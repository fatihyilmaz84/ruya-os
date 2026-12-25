# Proposed spec text (RUY-2240)

To go into the specs after the owner's approval. The sentences and their Turkish are in `README.md` under Copy and move
into the specs with this text.

## For `04-design-system.md`, a new section 5.x "Games on a drive"

*(planned; RUY-2240; boards in `docs/design/rom-drives/`, repo only)*

**Storage pane.** A drive's row and its Options menu stay as they are.

| Drive | Menu, in order | Under the row (indent 36, fact rows 84) |
|---|---|---|
| can be used | Use for games…, Packages on this drive, Rescan, divider, Eject | as today |
| in use | Look for new games, Packages on this drive, Rescan, divider, Stop using for games…, Eject | Games: "214 games · 18.4 GB" from `ListLocations`, in place of the scan's number |
| in use, check running | the same with Stop looking first | "Looking for games", bar 260 (120 from 150 %), percent; then Games |
| in use, check ended with problems | as in use | a focusable row "3 games were not added", chevron; A opens the result sheet |
| can't be used | without Use for games; the menu's note says why | as today |
| not connected | no menu: A opens the remove card, hint "Stop using…" | value "Not connected"; Games with the last known numbers |

Drives that are not connected stand after the connected drives in use, before the others.

**Cards.** `DialogCard`, 1020 wide at most, radius L, padding 48 and 60. In order: title (Title), the facts (Body, `text`), what
happens (Body, `textDim`), "Asked by <app>." (Caption, only for an app's request), buttons 76 high, at least 300 wide.
Cancel is first and has the focus; B is Cancel.

| Card | Second button | Kind |
|---|---|---|
| Use SANDISK for games? | Use for games | secondary |
| Stop using SANDISK for games? | Stop using | danger |
| Move 120 games to SANDISK? | Move | secondary |
| Not enough room on …, Close … first | none | |
| "…" is open (eject) | Close game and eject | danger |
| Games are being moved to … (eject) | Stop and eject; the first is Keep moving | secondary |
| … was unplugged | Close game; the first is Keep playing | danger |

While the drive is prepared both buttons are dimmed, the second reads "Setting up…" and keeps the focus, B does nothing.
A refusal stays on the card: title "… can't be used for games", its sentence, Close (focus) and, where it can help, Try
again. At 200 %: title 40, padding 32 and 40, gap 20, and the move card leaves out how a move works.

**Drive list for an app's request.** `GlassSheet` 1296, rows 112 high, 16 apart, two lines. Drives that can't be used are dimmed
with the reason as second line; they take the focus and do nothing. One usable drive and no other: straight to the card.

**ROM Manager.** Tabs: Systems, Storage, Import, Settings.

- *Storage:* rows 1200 x 112. A running move or check first (`RomJobRow`, 140), then This console, the places with "214
  games · 18.4 GB" and their free space, "Not connected" or "Read-only", then "Use a drive for games…" (84), then
  the ended jobs under "Moves and checks". First focus: This console.
- *A place:* title is its name; Move games…, Stop using for games… (not for the console) and the facts in one line 84 high;
  the cover grid 24 under it with the system as second line. Away: the Unavailable pill on each, Move games… dimmed.
- *Choose what moves:* the Needs-a-system page. "All games" first, check marks, footer "2 of 1,070 chosen · 1.9 GB" and
  Choose where (primary). Also from a system's page with "Move games…" beside its Default app row.
- *Choose where:* `GlassSheet` 996, rows 112; every place but the one the games are on; "Another drive…" last.
- *A game:* "Stored on" is the first row of Details, full width (1200), A Move. With no drive it is a fact row. Away: Play and Delete…
  dimmed, one line for both.

**Result of a move or a check:** the import's result sheet. Header "116 games moved", "To SANDISK · 9.1 GB · 5 min ago", "4 games
stay where they were"; then "Not moved" with file name and sentence.

**Card and page of a game whose drive is away.** The Unavailable pill as it is; the card's second line is "On SANDISK" in
place of the system; the page's line is "Connect SANDISK to play this game.". On return pill and line fade (the
standard short fade; none with reduced motion). Order, scroll and focus do not change.

**Jobs.** `usb` plate, title is the target's name, line "Moving games · 3.6 of 9.6 GB · 24 MB/s · 5 min left" or "Looking for games
· …". Menu: Details, divider, Stop moving or Stop looking.

## For `02-shell.md`

**Storage.** An admin adds and removes a drive; a standard profile is asked for an admin's PIN first; a guest doesn't
see these rows. "Look for new games" calls `AddLocation` again. Plugging a drive in checks nothing by itself.

**Eject.** Before `Eject` the shell asks `HeldOpen` and `EntriesOn` for the volume, and looks for a move or check that uses it.

1. A game of the drive is open in this profile: the card with Close game and eject. It closes the app in the usual way,
   waits for it to end, then ejects.
2. It is open in another profile's app: the same card without that button, "Another profile has a game from it open."
3. A move or check uses the drive: the card with Stop and eject (`CancelJob`, wait for its end, `Eject`).
4. `busy` in spite of that: the toast for a busy drive as today.

**Pull.** When a location goes away without Eject:

1. A game of it is open: the card over the app, which takes the pad while it is up. The app is neither frozen nor closed.
2. Otherwise one toast, "SANDISK was unplugged", "214 games can't be played now". A move or check that stopped with it
   says so on its row and in its notification, not in a second toast.

When it is back: the "Drive inserted" toast with "SANDISK · 214 games are back". The library changes the affected
cards in place and does not reload. A game that was running has to be started again.

**An app's request** (`RomsManage` `Move`, `AddLocation`, `RemoveLocation`): only from the app in front, one card at a time, as the
import. The app never learns which drives are plugged in. For Add the shell shows the refusal itself; for Move and
Remove the card closes and the app says it.
