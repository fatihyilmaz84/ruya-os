# Access Epic Account: the app for the player's Epic Games library

Boards for RUY-2568 (2027-01-01), for the build tickets RUY-2570 (sign in), RUY-2571 (library), RUY-2572 (install)
and RUY-2573 (Home, Library, Play). **Nothing here is built.** The product decisions are ADR-018 with Amendment 1
(`docs/specs/00-overview.md`); the numbers are in `docs/specs/04-design-system.md` §5.22 and on the tickets.

The folder's name is the canvas title's ("RuyaOS Game Library App"). The games and pictures are invented; the QR
code is a drawn stand-in that cannot be scanned.

## Boards

`Main.dc.html` draws every state (props `screen`, `state`, `lang` en or tr, `size` 100, 150 or 200, `theme`, `app`).
Each other board is one state: `-tr` is Turkish, `-720` a 1280 x 720 screen, `-200` the UI size. The strip under a
screen is not part of the design: it says what the board is, the **focus** and what **B** does.

- `node render.js <png folder> [board ...]` makes pictures (headless Chrome, the kit's fonts, no network) and names
  cut and overlapping texts.
- `node make-boards.js` writes the boards and `canvas.json` again from its list.

| Page | Boards |
|---|---|
| 0 The name | `Names` |
| 1 Sign in | `Welcome`; `Qr`, `-checking`, `-offline`, `-refused`, `-down`; `Type`, `-empty`, `-bad` |
| 2 The phone page | `Phone`, `-pasted`, `-bad`, `-done`, `-closed` |
| 3 Your games | `Games`, `-installed`, `-states` (the card's pills), `-loading`, `-empty`, `-error`, `-offline`, `-signedout`, `-noresult` |
| 4 A game | `Game`, `-maynotrun`, `-onconsole`, `-signin`, `-downloading`, `-paused`, `-waiting`, `-failed`, `-diskfull`, `-installed`, `-shared`, `-update`, `-updating`, `-running`, `-busy` |
| 5 Warning, install, remove | `Warn`, `-launcher`; `Sheet`, `-checking`, `-nospace`, `-failed`; `Confirm-cancel`, `-uninstall`, `-remove`, `-signout` |
| 6 Settings | `Settings`, `-signedout` |
| 7 On the console | `Home`, `Home-options`, `Library`, `Library-source`, `Console-game` |

## Focus and Back

| Screen | Focus starts on | B |
|---|---|---|
| First screen | Sign in | nothing; Guide leaves the app |
| QR | Type the code instead (on an error: Try again, Right: Type the code); no stop while signing in | the first screen |
| Type the code | the code row, Down: Sign in (dimmed while empty) | the QR screen |
| Your games | the first card; Up: the filter bar, then the tabs; coming back, the game's card | nothing (the app's first tab) |
| Your games, empty or error | Check again, or Try again; Up: the tabs | nothing |
| Your games, loading | the Games tab | nothing |
| Game, not installed | Install | Your games, on this card |
| Game, downloading | Pause, Right: Cancel download | the same |
| Game, paused or disk full | Resume, Right: Cancel download | the same |
| Game, failed | Try again, Right: Cancel download | the same |
| Game, waiting | Cancel download | the same |
| Game, installed | Play, Right: Uninstall or Remove | the same |
| Game, update ready | Play, Right: Update, then Uninstall | the same |
| Warning "This game may not run" | Cancel, Right: Install anyway (then the install sheet) | is Cancel |
| Install sheet | Install, Left: Cancel; Cancel while checking or without room | is Cancel, focus on Install |
| Confirms | the safe button, on the left | the same as the safe button |
| Settings | Sign out (Sign in again after Epic ended it); Up: the tabs | Your games tab |

## Decisions

| # | Decided | By | Why |
|---|---|---|---|
| D1 | The app is "Access Epic Account", Turkish "Epic Hesabı Erişimi" | the owner, 2027-01-01 | a plain name that says what it is; ADR-018 Amendment 1 is updated |
| D2 | The app has a Play button, which asks the console to start the game | proposed here, **not answered by the owner** | as ROM Manager does; the game also starts from Home and Library |
| D3 | "Who else has it" names nobody: "another player" | proposed here, **not answered** | apps never get profile names (ADR-022) |
| D4 | Sign out takes this player's games off Home and Library until they sign in again; files and saves stay | proposed here, **not answered** | nothing is deleted by signing out |
| D5 | A game that likely will not run says so on its page, and Install asks before the size sheet | proposed here | nothing is downloaded by mistake |
| D6 | No Downloads tab in the app: the console's Downloads page shows them (RUY-454) | proposed here | one place for downloads |
| D7 | "Remove" for a game another player has too, "Uninstall" when the files go | proposed here | the button says what happens |

The owner saw the boards on 2027-01-01 and chose the name. D2 to D7 stand until they say otherwise.

## Open for the build tickets

- **The phone page** is served only while the QR screen is open, at an address with a random token, by IP number. On
  the home network it is plain HTTP, so the one-time code crosses it unencrypted: RUY-2567 or RUY-2570 says whether
  that is acceptable. The image's firewall must let the port in.
- **Epic's sign-in address and the length of the code** on `Type` and `Phone` are what Legendary documents; RUY-2567
  confirms them.
- **"Your saves stay"** must be true: a player's saves and prefix are not deleted with the shared game files.
- **Not drawn:** the sign-in that cannot be stored ("Your sign-in could not be saved. Try again." as an error line on
  the QR screen), and age ratings for child profiles.
- The app needs its own 2:3 cover and icon (`04` §5.13).
