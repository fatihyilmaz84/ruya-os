# Storage drives

Boards for RUY-2388 (2026-12-27): a second or third drive inside the console, set up by RuyaOS for games (ADR-071).
**A proposal, after a design and a UX review (round 3): not approved by the owner, nothing here is built.** It adds to `docs/design/rom-drives` (04 §5.18,
02 §1.12), whose cards, rows, sheets and rules for drive names hold here too. Builders: RUY-2389 (Storage), RUY-2391 (Install to),
RUY-2394 (missing), RUY-2396 (Store), RUY-2398 (package page), RUY-2401 (move, stop using), RUY-2402 (failing), RUY-2403 (a drive from
before), RUY-57 (format a stick: the erase card is shared).

This folder is **repo only**. Drives, games and sizes are invented, covers are coloured cards with a letter.

## Boards

`Main.dc.html` draws every state (props `state`, `lang` en or tr, `size` 100 or 200, `theme`); each other board is one state: `-tr`
Turkish, `-200` the UI size, `-720` a 1280 x 720 screen. The strip under a screen is not part of the design: what the board is, the
**focus** (1 is where it starts) and what **B** does.

- `node render.js <png folder> [board ...]` makes pictures (headless Chrome, the kit's fonts, no network).
- `node make-boards.js` writes the boards and `canvas.json` again from its list.

| Page | Boards |
|---|---|
| 1 Settings > Storage | `Storage`, `Storage-top` (the page's top), `Disk` (not set up, with what is on it), `Disk-cant` (why not), `States` (read-only, missing, different, damaged), `Disk-cut` (after a power cut) |
| 2 Set up a drive | `Erase` (with Windows), `Erase-plain`, `Erase-stick` (RUY-57), `Pin`, `Pin-who`, `Busy`, `Ready`, `Refused` (nothing changed), `Refused-erased` |
| 3 Install to | `Install` (Store), `Install-one` (one place), `Install-package`, `Install-import`, at 200 % also `Import-one` (one place), `Import-full`, `Import-known`, `Import-room` (no room), `Import-skipped`, `Import-why` (what is not imported), `Choose`, `Choose-four` (four places), `Room`, `Room-disk` (full, and a drive is not set up), `Choose-room`, `Default-away`, `Nowhere`, `Choose-none` (its sheet), `Default` (the setting) |
| 4 A drive's menu, its cards | `Menu`, `Missing`, `Missing-empty`, `Different`, `Damaged` |
| 5 A game on a missing or full drive | `Grid-away`, `Page-away`, `Update-full` |
| 6 Stop using, move | `Stop`, `Stop-drives` (another drive), `Stop-empty`, `Stop-room`, `Leave`, `Left` (after it), `Stop-moving`, `Move-game` |
| 7 What an admin is told, a drive that fails | `New-toast`, `Away-toast`, `Failing-toast`, `Failing`, `Failing-move` |
| 8 A drive from before | `Before`, `Before-choose`, `Keep-confirm` (no admin has a PIN) |

At 200 % a page is drawn scrolled to what has the focus.

## Decisions

| # | Decided | Why |
|---|---|---|
| S1 | A disk that is not set up is a row under Drives, "1 TB · Not set up"; what is on it stands under it as fact rows | The pane already lists a USB drive's contents that way. The player sees "Windows" before any question |
| S2 | A on it opens the question at once, no menu | One action needs no menu (D3 of `rom-drives`) |
| S3 | One card asks, not a page of contents and then a card. The title names the drive and its size; an amber line comes first when a system is on it; then what is lost | Few steps. The contents were on the row a moment ago and are named again |
| S4 | The card says "Erase" in its title and on its red button, never "format", "partition" or "initialise" | That is what happens to the player's files. "Format" stays only where a stick is formatted (RUY-57) |
| S5 | Cancel has the focus, then the PIN is asked | The PIN is the second guard, so no third question |
| S6 | The pad opens on the signed-in admin's own PIN. "Whose PIN?" comes only when that admin has none and others do | The rows are for admins only, so the person is known. A list there would be a step without a question |
| S7 | No name is asked. The drive is called "Games drive" ("Games drive 2" when that is taken); Rename… is in its menu | A keyboard in the middle of a setup is a hurdle; the name is easy to change |
| S8 | The success card asks one thing: "Where should new games go?" The console has the focus; its title says the new name | Most people add a drive because the console is full. Nothing changes unless they choose it |
| S9 | The default is one row, "Install new games to", above the drives. It is **not** in a drive's menu | From a drive's menu nobody could set it back to the console, and two places for one setting drift apart |
| S10 | "Install to" is one row **beside** Install, as high as the button: name and free space on its second line. Install keeps the first focus, the row is one Right | One press still installs. The header has no room for a row under or over Install (112 between 702 and 766; none at 200 %). Beside it, nothing on the page moves at any size |
| S11 | Choosing a place closes the sheet with the focus on **Install** | The next press is what the player came for |
| S12 | When the default can't take the game, Install stays lit and A on it opens the same sheet; the choice there installs | A dimmed button would make the player look for the reason. Nothing is switched silently, and it is one press more |
| S13 | A missing internal drive is "Not found", not "Not connected"; the game page says "Games drive was not found. Saves are safe. See Settings > Storage." | "Connect Games drive" is no advice for a drive inside the case. One line, as 200 % has room for one: what is wrong, that nothing is lost, where to go on. USB drives keep their words |
| S14 | A on a missing drive first says how to get it back, with its model and size, then offers "Forget its games". A drive that is not recognised or can't be read has the same card | It is usually a loose cable. The name says nothing to someone who opens the case. Forgetting is final for the library |
| S15 | Stop using… offers a row for each place to move everything to, and one to leave the games. Moving starts after the PIN; leaving asks once more | Only leaving loses something. Three buttons do not fit a card in Turkish |
| S16 | When the games don't fit, that row is dimmed with the numbers and still has the first focus | The first focus must not land on "Leave". The reason is read first |
| S17 | A failing or read-only drive has "Move its games…" as a row of its own under it | The way out must be seen, not found in a menu |
| S18 | From a failing drive, what fits is moved, the games played last first; the row says how many stay | All or nothing (S16) is right for tidying up, wrong for a rescue |
| S19 | A drive from before: "Keep the ROMs" first, then "Erase and set up", which goes on to the erase card | The one that keeps something comes first |
| S20 | At 200 % the import sheet has a form of its own (`Import-one-200`, with the row `Install-import-200`): the answer keeps its place at the right, what was found scrolls at the left | See "The import sheet at 200 %" |
| S21 | An admin is told once for each drive and cause: a new one that can be used, one that is away or can't be read, one that fails | A drive that is silently there or silently gone is the player's riddle. Never at a child's or guest's sign-in |
| S22 | When no place has room and a drive is not set up, the page says so to an admin (`Room-disk`) | That is the moment the drive is wanted. While another place has room, `Choose-room` is the shorter way and the line is left out |
| S23 | After Stop using, the drive's row stays as "Used by RuyaOS before", and the toast says when it may be taken out | The drive is still in the console |
| S24 | An update goes where the game is. Without room there, Update stays lit and its card offers to move the game | Nothing is moved silently, and the version that is there still plays |
| S25 | A chevron means one more question or page. A row that only asks the PIN has none | "Move everything" and "Keep the ROMs" act; "Leave" and "Erase" ask first |

## Where ADR-071 or a ticket made a poor screen

The lead amends the ADR and the tickets for these.

1. **`SetDefault` with a PIN (point 5).** S8 would ask for the PIN a second time within a minute, for something harmless: whoever may
   install may choose any place anyway. Better: `SetDefault` and `Rename` need an admin, no PIN. `Prepare`, `Use` and `Release` keep it.
2. **A read-only drive and "remove the source" (points 13 and 14).** The shell is to offer moving games off a read-only drive, but
   a move ends with removing the source, which can't be done there. For ROMs, 04 §5.18 says today that such games "stay
   there". Better: for a storage drive the move ends when the record points to the new copy; what is left behind counts for nothing.
3. **"Is not the default" and "never changed silently" (points 12 and 14)** contradict each other for a failing drive. The boards keep
   the setting and treat the drive as one that can't take games: "Games drive · Takes no new games".
4. **Moving off refused when not all fits (point 14)** is right for Stop using, not for a failing drive (S18). `Storage1`'s move of a
   whole drive needs to allow a part, and to say how many fit.
5. **"A LUKS member is refused" (RUY-2385).** A disk from an old computer is often encrypted. Closed and unused, it is data like any
   other and can be erased. Refuse only what is in use; else the player needs a computer to empty their own disk.
6. **Leave it, then use it again (points 9 and 14).** Only ROMs come back; Store and .play games are installed again. `Leave` says so
   before, because nobody expects it. No change asked.
7. **"Make it the default" in the drive's menu** (the task's words) became S9.

## Sizes and components

- **Reused as they are:** `SettingRow` (84; 112 with two lines), `UsageRow`, `SettingsPane`, `OptionsMenu` (560), `GameHeader`, `DialogCard` (1020,
  compact at 200 %), `GlassSheet` (996 to choose a place, 1200 for the ways; padding 48), `WholeRowsList`, `PinPad`, `TextEntry`, toast,
  notification row, the Unavailable pill, `JobResultSheet`. No new token.
- **One named gap for 04: `InstallPlaceRow`** with its sheet, below. It is a thin wrapper of `SettingRow` (kind page, `detail`, `detailColor`).
  `detail` elides at its end, so the wrapper shortens the **name** itself and never the free space.
- **Sheet rows:** 112 high, 16 apart; two text lines under the label come from `SettingControl.detailExplains`, which works on any row (its
  comment and 04 only need to say so). At 200 % rows are 96 with one line under the label (places, `Stop`), 124 with
  two (`Failing-move`, `Before-choose`), 12 apart; sheet padding 48 at the sides, 24 above and below, in the band 27 to 449.
- **A list that does not fit** is a `WholeRowsList`: whole rows, then `peek` 48 (12 of it the gap) of the next at `peekOpacity`; the sheet's padding stays
  free below it. It opens scrolled to the row
  with the focus and follows it row by row. At 200 % that is two rows and the peek (`Choose-four-200`, `Stop-drives-200`).
- `GameDriveCard` can carry the erase card. **It needs one named slot, `warning`:** a line in `warningText` between title and text.

**The game page's header** (`Install`, all in design px, 04 §5.16)

| | 100 % | 200 % (960 x 540) |
|---|---|---|
| Install | x 408, y 618, 280 x 84 | x 48, y 273, 280 x 84 |
| Install to | x 712, y 618, 536 x 84 | x 352, y 273, 536 x 84 |
| What moves | nothing: 280 + 24 + 536 is the text column's 840 | nothing: "Room" as built keeps the title and one status line |
| Status lines | above the buttons as built: "Download …", then "An admin's PIN is needed to install this app." | the latest only: the PIN line when there is one, else "Download …" |

The row takes what is left of the text column (840) beside the button and the gap of 24: 536 beside a button of 280, less when its word is longer.
It is there only while the button says Install, there are two places or more, and **no other button stands there**: while the Store is down
"Try again" does, and the row is hidden until it has gone. It goes when the job
starts, with the focus on the button. `GameHeader.actions` needs one more kind of entry, a place, so that Left, Right and "Room" count it.
Down from either goes to the first block, as from every button of the header.

**The package page.** As built it has its own header: the row stands beside Install at x 400, y 538, 536 x 84, and nothing moves. That header
has no form for 200 % (its text column is 124 wide there by the code: 864 less the 704 picture and 36), so `Install-package-200` shows the
header it gets with RUY-2157; where its trust row stands at that size is that ticket's.

**The import sheet at 200 %** (S20; RUY-2408 builds it without the row, RUY-2391 adds the row). As built it has one form for all sizes. By the
numbers in `ImportSheet.qml` its preview does not fit there: the sheet may be 422 high, but header, "To copy" card and gaps put Import at about
y 550 of 540, under the screen's edge. (Worked out from the code, not run.) So, at every size where it does not fit:

| Built part | In this form |
|---|---|
| glyph, title, caption | no glyph, as the result form does. The title is the drive's name, one line; the caption "3 GB to copy · exFAT · 64 GB", `typeCaption` |
| "To copy" card | goes: the size is in the caption, its sentences are **the line above Import** (below) |
| "Found on the drive" label | goes |
| all groups | left column 448, rows 96, 12 apart, two and a peek; 24 inside the rows, so that "Game Boy Advance" is whole |
| "Not imported" and its lines | **the last row of that list** (`Import-skipped-200`): "Not imported", under it the short forms below, a chevron. A ("Read") opens the sentences as built, in full, as a view of the same sheet (`Import-why-200`) |
| "Show problems" | the last row of that view |
| the needs-a-system note | goes; its row says "Needs a system" |
| right column | 320, standing on the sheet's inner end, so that no button moves when the line changes. **One place:** the line, Import, Cancel (12 apart). **With the row:** the row at the top, the line, Import. The Cancel button has no room there: B is Cancel, as everywhere, and the hint bar says so |

**The line above Import** (`typeCaption`, ends 14 above the button, grows upwards; up to 5 rows with one place, 3 with the row). Its numbers are those
of the systems that are **on**, as built: turn one off, and the line and Import change at once. "Turn a system off" is said only when the scan found
more than one group, else the last sentence is the one in brackets.

| When | Colour | Import | EN | TR |
|---|---|---|---|---|
| room enough, or nothing is on | `textDim` | as built | The drive is not changed, and nothing on it is run. | Sürücü değiştirilmez ve içindeki hiçbir şey çalıştırılmaz. |
| one place, no room (`Import-full`) | `errorText` | dimmed | as built: Only 1.1 GB is free on this console. Turn a system off, or free some space. (Free some space first.) | as built |
| the same, and games that are there need the room (`Import-known`; `knownTooBig`) | `errorText` | dimmed | Only 1.1 GB is free, and 9.3 GB is needed: games you have are copied too. Turn a system off, or free some space. (Free some space first.) | 1,1 GB boş, 9,3 GB gerekiyor: sizde olanlar da kopyalanır. Bir sistemi kapatın ya da yer açın. (Önce biraz yer açın.) |
| the place in the row has no room, another has (`Import-room`) | `warningText` | lit, asks where | Needs 3 GB. Choose another place, or turn a system off. (Choose another place.) | 3 GB gerekiyor. Başka bir yer seçin ya da bir sistemi kapatın. (Başka bir yer seçin.) |
| no place has room | `errorText` | dimmed | No place has 3 GB free. Turn a system off, or free some space. (Free some space first.) | Hiçbir yerde 3 GB boş yok. Bir sistemi kapatın ya da yer açın. (Önce biraz yer açın.) |

With the row the number is what the import needs while it runs, so it needs no word for `knownTooBig`. The free space is in the row; with one place
and room enough it is not said. First focus as built: Import, or the first system when nothing can be imported.

**The short forms of "Not imported"**, joined with " · ", warnings first, the end elided (A reads all). The row is `warningText` when a warning is in it, else `textDim`.

| Line as built | EN | TR |
|---|---|---|
| set(s) missing files (warning) | 1 incomplete | 1 set eksik |
| file(s) can't be imported (warning) | 3 can't be imported | 3 dosya aktarılamıyor |
| already in your library | 2 already there | 2 oyun zaten var |
| file(s) are not games | 5 not games | 5 dosya oyun değil |

In the full view more than two incomplete sets are one sentence: "12 sets are missing files and are skipped: A, B and 10 more." / "12 set eksik dosyalar
yüzünden atlandı: A, B ve 10 set daha."

At 100 % the row replaces "212 GB free on this console" in the To copy card; with one place that line stays. **A place without room at 100 %:** the card says
the sentences above for the row, Import stays lit while another place has room, and A on it opens the sheet `Choose-room` with the hint "Import here".

## Text for 04 §5.18

> **`InstallPlaceRow`** ("Install to"): a page `SettingRow` with `detail` "<name> · <free> free" in `text`, or the reason in `warningText` when the place
> can't take the game. The name elides, never the free space. Beside a header's Install it is 84 high and takes what is left of the text
> column; under 500 wide name and free space are two lines, 144 high ("1.1 GB free" in `warningText`, without "Only"). Hint: Change. It is shown with two places or more. **`InstallPlaceSheet`:** `GlassSheet` 996, title, what the game needs, a
> 112 row (96 at 200 %) for each place (the console first, then drives by name, those that can't take it dimmed with the reason); the chosen one has
> `check_circle`, the default the value "Default". Whole rows scroll with a peek. A sets the choice and returns to Install. Opened from Settings, A sets the default and returns to its row; opened by Install
> or Import itself, A acts at once (hint: Install here, Import here). When no place can take it, no row names A.

> **A drive's value colours:** Failing and Can't be read `errorText`; Read-only and Not recognised `warningText`; Not found and all others the
> label's colour. The word always says it, never the colour alone.

## Text for 04 §5.16 and §5

> §5.16, Buttons: **An action of kind `place`** ("Install to", §5.18) is an `InstallPlaceRow` after the primary button: 84 high, as wide as what is left
> of the text column. It is a stop of the button row (Left, Right), counts in `textRight`, and is hidden while any other secondary button shows.

> §5, Setting row kinds: `detailExplains` lets the second line wrap to two lines and keeps it undimmed, on **any** row, not only a dimmed one; the
> owner gives the row its height.
> §5, Dialog card: `GameDriveCard` has a line `warning` between title and text, `typeBody` in `warningText`, "" for none: what the player must not miss
> (a system on the drive, games that leave the library).

**The erase card's slots (RUY-2389 and RUY-57)**

| Slot | A drive inside | A USB stick |
|---|---|---|
| Title | Erase Vega SSD 870 (1 TB)? | Erase SANDISK (64 GB)? |
| Amber line, only when true | Windows is on this drive. It will not start any more. | 214 games of your library are on this drive. They leave it, for every profile. |
| What is lost | up to two names, then "and all other files, photos too" | the scan's kinds, then the same words |
| Last line (left out at 200 %) | After that, all of it is for games. | After that it works on this console and on computers. |
| Red button | Erase and set up | Erase and format |

A stick with a system on it and with games says both amber sentences. While a move, a check or an open game uses the stick, RUY-57
shows the eject's cards of `rom-drives` instead; its note "Formatting it as exFAT on a computer erases it" goes with RUY-57.

## Focus and Back

| Screen | First focus | A | B |
|---|---|---|---|
| Storage | Free space; after a card or sheet the row that opened it | the row's hint: Options, Set up…, Move, Why, Select | the category list, on Storage |
| Erase | Cancel; Right the red button | the PIN, then Busy | Cancel; the disk's row |
| Pin | key 1 | a digit | deletes a digit; on the empty pad the erase card, on Cancel (from `Pin-who`: that admin's row) |
| Busy | the dimmed button | nothing | nothing; no hint names it. It is replaced by Ready or Refused |
| Ready | This console | sets the default, closes; focus on the drive's row | This console |
| Refused | Close | closes | Close; the disk's row |
| Store, package | Install; Right the row (hint Change) | installs to the place in the row | back, as today |
| Import sheet | Import, or the first system when nothing can be imported; Up the row (hint Change), Left the systems | imports | Cancel |
| Import-why | Show problems, if there | opens the problems, as built | back to the row Not imported |
| Choose | the chosen place | takes it, closes, focus on Install (or Import) | nothing changes; the row |
| Choose-room | the first place with room | **installs there** (hint "Install here") | nothing is installed; Install |
| Choose-none | the first row; no row can be chosen | nothing, no hint | closes; the row |
| Update-full | Close | closes | Close; Update |
| Default | the place that is set | sets it, closes; the row | nothing changes; the row |
| Missing, Different, Damaged | Close | closes | Close; the drive's row |
| Stop | the first place where everything fits; none: the first row, dimmed | the PIN, then it starts; focus on the drive's row | cancels; the drive's row |
| Stop-empty | Cancel | cancels | Cancel; the drive's row |
| Leave | Cancel | the PIN, then `Left`: the same drive's row, now "Used by RuyaOS before". After Forget or for a drive that is away the row is gone: its neighbour | Stop, on Leave the games |
| Failing-move | the first place that can take a game | the PIN, then it starts | cancels; Move its games… |
| Before-choose | Keep the ROMs | the PIN, or the erase card | cancels; the drive's row |
| Keep-confirm | Cancel | cancels | Cancel; Before-choose, on Keep the ROMs |

Dimmed rows take the focus, show their reason and name no A. A sheet whose place went away meanwhile keeps the focus on that row and dims it.

**Who sees what.** Admin: everything. Standard profile and guest: the drives and their games as facts, no "Install new games to", no disk that
is not set up, no menu. Whoever may install sees "Install to". Only an admin sees
the line of `Room-disk` and gets the notifications of drives.

**While it is set up** the console does not go to sleep and offers no restart. Guide opens the Hub; coming back shows the card or its result. After a
restart of the shell the job record gives the same card.

## Copy

Names of drives, disks and what is on them come from outside: plain text, cut at 30 characters in a title. In Turkish a drive name takes no suffix:
"Oyun deposu sürücüsüne". The copy on the boards is not repeated here.

**The value of a drive's row**

| State | EN | TR | A |
|---|---|---|---|
| ready | 812 GB free of 1 TB | 1 TB içinde 812 GB boş | Options |
| `read-only` | Read-only | Salt okunur | Options |
| SMART failing | Failing | Arızalı | Options |
| SMART warns | the free space; Health says "Check soon" | "Yakında kontrol edin" | Options; still takes games |
| `missing` | Not found | Bulunamadı | the card `Missing` |
| `different` | Not recognised | Tanınmadı | its card, below |
| `damaged` | Can't be read | Okunamıyor | its card, below |
| not set up | 1 TB · Not set up | 1 TB · Hazırlanmadı | Set up… / Hazırla… |
| from before | 1 TB · Used by RuyaOS before | 1 TB · Önceden RuyaOS kullandı | Set up… / Hazırla… |
| can't be used | Can't be used | Kullanılamaz | Why / Neden |

`Missing`, `Different` and `Damaged` are one card: Close with the focus, the red "Forget its games", and "Gone for good? …" above it. Without games on the
drive "There are no games on it." stands there and the button is "Stop using", not red (`Missing-empty`; the other two the same way).
Not known which model it was: "check the drive inside" without the name.

A drive that RuyaOS set up and that has no ROMs on it (also one whose games were all moved away): A opens the erase card at once, as "Keep the
ROMs" would keep nothing.

**A disk that can't be used** (toast "<name> can't be used" / "<name> kullanılamaz"; the codes are proposals for `ListCandidates`)

| Code | EN | TR |
|---|---|---|
| `raid` | It belongs to a group of drives (RAID) | Bir sürücü grubunun (RAID) parçası |
| `in-use` | The console is using something on it | Konsol üzerindeki bir şeyi kullanıyor |
| `read-only` | It can't be written to | Üzerine yazılamıyor |
| `failing` | It is failing and would lose your games | Arızalı, oyunlarınız kaybolabilir |
| `too-small` | It is too small for games | Oyunlar için çok küçük |
| `unknown` | The console can't tell what is on it | Konsol üzerinde ne olduğunu anlayamıyor |

The console's own disk is "This console" and never a row here. A drive on a cable that can be unplugged stands with the USB drives.

**What is on a disk** (rows under it, largest first, at most three, then "Other" / "Diğer")

| Found | EN | TR |
|---|---|---|
| Windows | Windows | Windows |
| another system | Another system | Başka bir sistem |
| a labelled part | “Data” | “Data” |
| a part without a name | Files | Dosyalar |
| encrypted | Locked files | Kilitli dosyalar |
| nothing | Nothing on it | Boş |

On the card: "Another system is on this drive. It will not start any more." / "Bu sürücüde başka bir sistem var. Artık açılmaz."; two of
them "Windows and another system are on this drive. They will not start any more." / "Bu sürücüde Windows ve başka bir sistem var. Artık
açılmazlar."; an empty disk "There is nothing on it." / "Üzerinde bir şey yok.".

**Set up, refused** (title "<name> was not set up" / "<name> hazırlanamadı"; under each "Nothing on the drive was changed." / "Sürücüde hiçbir şey
değişmedi." as long as `erased` is false. The codes follow RUY-56)

| Code | EN | TR |
|---|---|---|
| `busy`, in use | The console is using something on it. Restart the console, then try again. | Konsol bu sürücüdeki bir şeyi kullanıyor. Konsolu yeniden başlatıp yeniden deneyin. |
| `busy`, another one runs | Another drive is being set up. Wait until that is done. (Try again) | Başka bir sürücü hazırlanıyor. Bitmesini bekleyin. |
| `changed` | The drive is not the one you chose any more. Look at it again in Storage. | Sürücü artık seçtiğiniz sürücü değil. Depolama'da yeniden bakın. |
| `system-drive`, `not-internal` | This drive can't be used for games. | Bu sürücü oyunlar için kullanılamaz. |
| `read-only` | The drive can't be written to. | Sürücüye yazılamıyor. |
| `forbidden` | Only an admin can set up a drive. | Sürücüyü yalnızca bir yönetici hazırlayabilir. |
| `limit-reached` | The console can't use more drives. Stop using one first. | Konsol daha fazla sürücü kullanamaz. Önce birini bırakın. |
| no answer | The console did not answer. Look at the drive in Storage before you try again. (without "Nothing … was changed") | Konsol yanıt vermedi. Yeniden denemeden önce Depolama'da sürücüye bakın. |
| `failed`, not erased | The drive could not be set up. (Try again) | Sürücü hazırlanamadı. |
| `failed`, erased | The drive stopped answering. What was on it is erased. (Try again) | Sürücü yanıt vermiyor. İçindekiler silindi. |

`wrong-pin` and `locked-out` stay on the pad with its own words. No admin has a PIN: no pad, the question alone.

**Install to**

| State | EN | TR |
|---|---|---|
| default takes no games | Games drive · Takes no new games | Oyun deposu · Yeni oyun almıyor |
| too little room, the row | This console · Only 3 GB free | Bu konsol · Yalnızca 3 GB boş |
| sheet title, missing | The console can't find Games drive | Konsol Oyun deposu sürücüsünü bulamıyor |
| sheet title, takes no games | Games drive takes no new games | Oyun deposu yeni oyun almıyor |
| hint in the import sheet | Import here | Buraya aktar |
| the app is on another drive already (`elsewhere`) | It is already installed on Old SSD. | Zaten Old SSD sürücüsünde kurulu. |
| the place went away before the start | Games drive was not found. Nothing was installed. | Oyun deposu bulunamadı. Hiçbir şey kurulmadı. |
| Downloads, first part of the line | To Games drive | Oyun deposu sürücüsüne |

A choice other than the default holds until the page or sheet closes. An update has no row: it goes where the game is.

**Move and stop using**

| What | EN | TR |
|---|---|---|
| everything fits, Failing-move | All 14 games fit: 212 GB free. | 14 oyunun hepsi sığıyor: 212 GB boş. |
| nothing fits | Not enough room: 3 GB free | Yeterli yer yok: 3 GB boş |
| one stays | 13 of 14 games fit, the ones played last first. The other one stays on the drive. | 14 oyundan 13'ü sığıyor, son oynananlar önce. Diğeri sürücüde kalır. |
| a game is open | the card "Close … first" of `rom-drives` | |
| it updates | “Turbo Racer” is being updated. Move it when that is done. | “Turbo Racer” güncelleniyor. Bitince taşıyın. |
| Play while it moves | It is being moved. You can play it when that is done. | Taşınıyor. Bitince oynayabilirsiniz. |
| menu while it runs | Stop moving | Taşımayı durdur |
| done, notification | Games drive is no longer used · 14 games moved. Take it out only when the console is off | Oyun deposu artık kullanılmıyor · 14 oyun taşındı. Yalnızca konsol kapalıyken çıkarın |
| ended early | The move did not finish · 12 games moved. Games drive is still in use. | Taşıma tamamlanmadı · 12 oyun taşındı. Oyun deposu hâlâ kullanılıyor. |
| left, toast | Games drive is no longer used · Take it out only when the console is off | Oyun deposu artık kullanılmıyor · Yalnızca konsol kapalıyken çıkarın |

"You can't go back to the previous version after this." is on `Move-game` only when there is one; on `Stop` it is not said, as it has no choice in it.
The result sheet, the reasons of a game that stayed and Stop moving are those of `rom-drives`.

**An update without room** (`Update-full`)

| Where | EN | TR |
|---|---|---|
| the page's status line, amber | No room for the update on Games drive | Oyun deposu sürücüsünde güncelleme için yer yok |
| no other place has room for the game | It needs 6 GB on Games drive, and 2 GB is free. Free some space there first. (Close alone) | Oyun deposu sürücüsünde 6 GB gerekiyor, 2 GB boş. Önce orada yer açın. |
| an update that runs by itself, notification | Turbo Racer was not updated · No room on Games drive | Turbo Racer güncellenmedi · Oyun deposu sürücüsünde yer yok |

**What an admin is told** (one notification for each drive and cause, at the next sign-in of an admin or at once; never at a child's or a guest's. It is
not said again until the cause has gone and come back)

| Cause | EN | TR | Action, opens |
|---|---|---|---|
| new | New drive found · Vega SSD 870, 1 TB. Use it for games? | Yeni sürücü bulundu · Vega SSD 870, 1 TB. Oyunlar için mi? | Set up / Hazırla: its row |
| missing | Games drive was not found · 14 games can't start. Saves are safe | Oyun deposu bulunamadı · 14 oyun oynanamıyor. Kayıtlar güvende | Details / Ayrıntılar: `Missing` |
| different | Games drive was not recognised · 14 games can't start. Saves are safe | Oyun deposu tanınmadı · 14 oyun oynanamıyor. Kayıtlar güvende | Details: `Different` |
| damaged | Games drive can't be read · 14 games can't start. Saves are safe | Oyun deposu okunamıyor · 14 oyun oynanamıyor. Kayıtlar güvende | Details: `Damaged` |
| failing | Games drive may stop working · Move its 14 games to a safe place | Oyun deposu bozulabilir · 14 oyununu güvenli bir yere taşıyın | Move games / Oyunları taşı: `Failing-move` |
| read-only | Games drive is read-only · It takes no new games. Move its 14 games | Oyun deposu salt okunur · Yeni oyun almıyor. 14 oyununu taşıyın | the same |

- **New** is a drive that can be set up and was never told. A drive with Windows or another system on it is **not** announced: nobody should be
  nudged to erase the other half of a PC with two systems. Its row is in Storage all the same. A drive from before is announced, but not one this console stopped using itself.
- Without games: missing, different and damaged say only the title, failing "It takes no new games", with no action "Move games".
- On the game page a drive that is not recognised or can't be read has the same line with its own first sentence ("Games drive can't be read.").

**Other words:** rename title "Name of the drive" / "Sürücünün adı"; after Keep the ROMs the row "Looking for games" and the result sheet of a check
(`rom-drives`); a USB drive for games is a row of `Choose` in the ROM import only, a Store or .play game can't go there.

## Decided by the lead (2026-12-27)

1. **The PIN that erases a drive** is the signed-in admin's own; another admin's when that admin has none (`Pin-who`); when no admin has a PIN, the
   question alone. The helper must then take an admin who is not signed in. `Keep the ROMs` gets a question of its own in that case (`Keep-confirm`).
2. **`SetDefault` and `Rename`** need an admin, no PIN.
3. **From a failing drive** what fits is moved, the games played last first, and the words say how many stay.
4. **The success card asks** where new games go. 5. **"Games drive"** ("Oyun deposu") is given without asking.

Left as it was after the design review: the erase card's amber line keeps its colour and place, as a named slot, because it is the one sentence
that must be read. Its bold question line on `Ready` is a plain line now.

## Contract needs

- What was told about which drive, for the console and not for each profile, so that an admin hears it once.
- `ListCandidates`: a reason code per disk, and per part its kind, name and size; a state "from before".
- The job record keeps `erased` and that a set-up was cut short, until the disk is set up (`Disk-cut`).
- A place's record in one list for all three surfaces (console and drives: id, name, free, state, default), so a page opens with one call.
- For Stop using and `Failing-move`: number and size of the games of **all** kinds on a drive, how many fit in each place, and one job over ROMs, Store and .play games.
- `VerifyAdmin` gives the answer today; for an erase the PIN goes with the call (ADR-071 point 5), as `PinPad.collectAdmin` does.
