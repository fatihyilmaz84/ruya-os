# Games on a drive

Boards for RUY-2240 (2026-12-25): games (ROMs) that live on a USB or second drive (ADR-048 A42). **Approved by the owner
on 2026-12-25 with the recommended answer to all five questions; nothing here is built yet.** The rules are in `04-design-system.md` 5.18 and
`02-shell.md` 1.12, the builder tickets are in Paper Plane, the sentences for every answer are below under Copy.

This folder is **repo only**: it is on no canvas on claude.ai. Drives, games and apps are invented, the covers are
coloured cards with a letter.

## Boards

`Main.dc.html` draws every state (props `state`, `lang` en or tr, `size` 100, 150 or 200, `theme`). Each other board is
one state: `-tr` is Turkish, `-720` a 1280 x 720 screen, `-150` and `-200` the UI size. The strip under each screen is
not part of the design: what the board is, the **focus** (1 is where it starts) and what **B** does.

- `node render.js <png folder> [board ...]` makes pictures (headless Chrome, the kit's fonts, no network).
- `node make-boards.js` writes the boards and `canvas.json` again from its list.

| Page | Boards |
|---|---|
| 1 Settings > Storage | `Storage` (a drive with games, one that is away), `-free` (can be used), `-menu` (in use), `-cant` (why not), `-away`, `-check` (another console's games are being read), `-checked` (something was not added) |
| 2 The cards | `Add`, `-busy`, `-failed`, `-choose` (an app asks, several drives); `Remove`; `Move`, `-one`, `-long` (long drive name), `-room` (not enough room), `-open` (a game of the selection is open) |
| 3 ROM Manager | `Rm-storage`, `-empty`, `-failed`; `Rm-place` (the games of one place), `-place-away`; `Rm-choose`; `Rm-target`; `Rm-game`, `-game-away`; `Rm-stop`; `Result` (a move), `Result-check` |
| 4 Eject and unplug | `Eject-game`, `Eject-move`, `Pulled-game`, `Page-away`, `Grid-away`, `Grid-back` |
| 5 Jobs | `Jobs`, `Jobs-menu` |

States without a board of their own: loading (the page title alone, focus on the tab, as the ROM Manager does now); a
running check on Downloads (the move's row with other words); ejecting during a check (the move's card with other words).

## Decisions

| # | Decided | Why |
|---|---|---|
| D1 | "Use for games…" is the first row of the drive's own Options menu, not a button in the pane | A opens that menu on every drive already; a second place would split one drive over two |
| D2 | The reason a drive can't be used is the note at the end of that menu | The menu has a note line already. A dimmed row would need a second line it doesn't have |
| D3 | A drive that is away keeps its row; A goes straight to "Stop using…" | It has one action, and a menu with one row is a needless step |
| D4 | One card for add, remove and move, from Settings or an app; an app's request adds only "Asked by ROM Manager." | The player learns one question. The shell writes every word, so an app can't dress it up |
| D5 | Cancel has the first focus on all of them. Only Stop using and Close game are red; Move and Stop moving are neutral | Red means something is lost. A stopped move loses nothing |
| D6 | Not enough room blocks the whole move | Half a collection on each side is harder to understand than choosing fewer games |
| D7 | A selection with an open game can't move | The game reads its files; the card names the app to close |
| D8 | ROM Manager gets a Storage tab: the places, and what is being moved now | Where the games are is a place to go, not a setting. The place's page is also the filter by location |
| D9 | Choosing games to move is the page pattern of "Needs a system": rows, check marks, a footer | One way to choose many games, with "All games" as its first row |
| D10 | One game is moved from "Stored on" in its Details | The page already has its three buttons, and the row answers "where is it" too |
| D11 | A pull while its game runs is a card over the game, every other pull a toast | A toast over a game is one short line and may be switched off; here unsaved progress is at stake |
| D12 | The game is never frozen or closed by a pull | It may still be able to save, on the console |
| D13 | Cards of a drive that is away keep their place; the second line names the drive | Nothing jumps when a drive goes or comes back, and the focus stays |
| D14 | On Downloads, Stop moving asks nothing; in the ROM Manager it asks | Both as cancelling an import does there today |

## Copy

Names of drives, games and apps come from outside: plain text, cut at 30 characters in a title. After the title a long
drive name is "the drive". In Turkish a drive name never takes a suffix: "SANDISK sürücüsüne".

**A drive can't be used** (`LocationDrives` state; the menu's note, and shorter in `Add-choose`)

| Code | EN | TR |
|---|---|---|
| `unsupported` | Can't be used for games: its format is not supported. Formatting it as exFAT on a computer erases it. | Oyunlar için kullanılamaz: biçimi desteklenmiyor. Bilgisayarda exFAT olarak biçimlendirmek içindekileri siler. |
| `read-only` | Can't be used for games: it is read-only. Turn off its lock switch, then plug it in again. | Oyunlar için kullanılamaz: salt okunur. Kilit düğmesini kapatıp yeniden takın. |
| `twin` | This is a copy of a drive you already use for games. Unplug one of the two. | Bu, oyunlar için kullandığınız bir sürücünün kopyası. İkisinden birini çıkarın. |
| the call `failed` | Games can't be set up on drives right now. | Sürücüler şu anda oyunlar için ayarlanamıyor. |

**Add** (`AddLocation`; on the card, title "SANDISK can't be used for games". Try again only where marked)

| Code | EN | TR |
|---|---|---|
| `unsupported`, `read-only`, `twin` | the sentences above, without their first part | |
| `not-found` | The drive is no longer connected. | Sürücü artık bağlı değil. |
| `no-space` | There is no room left on the drive. Delete something on it first. (Try again) | Sürücüde yer kalmadı. Önce bir şey silin. |
| `limit-reached` | 16 drives are in use for games. Stop using one of them first. | Oyunlar için 16 sürücü kullanılıyor. Önce birini bırakın. |
| `busy` | The game library is busy. Try again in a moment. (Try again) | Oyun kitaplığı meşgul. Biraz sonra yeniden deneyin. |
| `not-allowed` | This profile can't change drives for games. | Bu profil oyun sürücülerini değiştiremez. |
| `invalid-argument`, `failed` | The drive could not be prepared. Try again. If that does not help, check it on a computer. (Try again) | Sürücü hazırlanamadı. Yeniden deneyin. Olmazsa sürücüyü bir bilgisayarda denetleyin. |

**Remove** (`RemoveLocation`; on the card, title "SANDISK is still in use for games" / "SANDISK hâlâ oyunlar için kullanılıyor")

| Code | EN | TR |
|---|---|---|
| `ok`, `not-found` | the card closes; toast "SANDISK no longer used", with games "Its games are still on the drive." | "SANDISK kullanılmıyor", "Oyunları hâlâ sürücüde." |
| `busy` | It is being searched for games. Wait until that is done, or stop it. (Try again) | Bu sürücüde oyun aranıyor. Bitmesini bekleyin ya da durdurun. |
| `invalid-argument`, `failed` | This could not be saved. Try again. (Try again) | Bu kaydedilemedi. Yeniden deneyin. |

**Move** (`Move`; the card closes and the app shows the sentence in its own place for refusals: ROM Manager as the caption of Choose where)

| Code | EN | TR |
|---|---|---|
| `ok` without a job (all are there already, or gone) | Nothing had to be moved. | Taşınacak bir şey yoktu. |
| `not-allowed` | This profile can't move games. | Bu profil oyun taşıyamaz. |
| `not-found` (the place) | That drive is no longer used for games. | Bu sürücü artık oyunlar için kullanılmıyor. |
| `unavailable` | These games can't be moved now. Check that the drives are connected and not locked. | Bu oyunlar şu anda taşınamıyor. Sürücülerin bağlı ve kilitsiz olduğundan emin olun. |
| `read-only` | The drive is read-only. | Sürücü salt okunur. |
| `busy` (a move, a check or an import runs) | The game library is busy. Try again when that is done. | Oyun kitaplığı meşgul. Bitince yeniden deneyin. |
| `failed` | The move could not start. Try again. | Taşıma başlatılamadı. Yeniden deneyin. |

**A game that did not move** (`JobProblems` of a move)

| Code | EN | TR |
|---|---|---|
| `no-space` | There was no room left on SANDISK. | SANDISK sürücüsünde yer kalmadı. |
| `too-big` | This drive can't hold files over 4 GB. | Bu sürücü 4 GB'tan büyük dosya alamaz. |
| `name-not-allowed` | A file name can't be used on a drive. | Dosya adı bir sürücüde kullanılamaz. |
| `source-changed` | Its files changed since it was added. Delete it, then import it again. | Eklendiğinden beri dosyaları değişmiş. Silip yeniden içe aktarın. |
| `changed` | This game was changed meanwhile. Try again. | Bu oyun bu sırada değişti. Yeniden deneyin. |
| `in-use` | It was open, so it stayed where it is. | Açık olduğu için yerinde kaldı. |
| `copy-failed` | It could not be copied. Try again. | Kopyalanamadı. Yeniden deneyin. |
| `drive-gone` | The drive was unplugged. | Sürücünün bağlantısı kesildi. |
| `drive-read-only` | The drive can't be written to. | Sürücüye yazılamıyor. |
| any other | This game couldn't be moved. | Bu oyun taşınamadı. |

To the console, `no-space` is "There was no room left on this console." / "Bu konsolda yer kalmadı."; on a drive without a label "… on the drive." / "Sürücüde yer kalmadı."

**A folder that was not added** (`JobProblems` of a check)

| Code | EN | TR |
|---|---|---|
| `not-one-game` | This folder does not hold exactly one game. | Bu klasörde tam olarak bir oyun yok. |
| `member-missing` | Part of this disc game is missing or doesn't match. | Bu disk oyununun bir parçası eksik ya da uyuşmuyor. |
| `link-or-device` | This is not a game file. | Bu bir oyun dosyası değil. |
| `unreadable` | This file could not be read. | Bu dosya okunamadı. |
| `index-full` | The library is full. Delete games you don't need, then look again. | Kitaplık dolu. Gereksiz oyunları silip yeniden arayın. |
| `duplicate` | This game is already in the library. | Bu oyun zaten kitaplığınızda. |
| `unfinished-change` | A change to this game was cut short. Copy it to another folder on a computer, then import it. | Bu oyunda bir değişiklik yarıda kalmış. Bilgisayarda başka bir klasöre kopyalayıp içe aktarın. |
| `bad-folder`, `id-taken` | This is not a game RuyaOS put here. To add it, copy it to another folder and import it. | Bunu buraya RuyaOS koymadı. Eklemek için başka bir klasöre kopyalayıp içe aktarın. |
| `unknown-system` | This console doesn't know this system. | Bu konsol bu sistemi tanımıyor. |
| `too-many-files` | This game has too many files. | Bu oyunda çok fazla dosya var. |
| `took-too-long` | The drive was too slow to read this game. | Sürücü bu oyunu okumak için çok yavaştı. |

**Another profile's game or job in the way of an eject** (the card with Cancel alone, RUY-2297)

| What | EN | TR |
|---|---|---|
| a game | Another profile has a game from SANDISK open. Close it in that profile, then eject the drive again. | Başka bir profilde SANDISK sürücüsünden bir oyun açık. O profilde kapatın, sonra sürücüyü yeniden çıkarın. |
| a move | Another profile has this move running. | Bu taşımayı başka bir profil başlattı. |
| a check | Another profile has a search on it running. | Bu aramayı başka bir profil başlattı. |
| both jobs | Wait until it is done, or stop it in that profile. Then eject the drive again. | Bitmesini bekleyin ya da o profilde durdurun. Sonra sürücüyü yeniden çıkarın. |

The toast of a pull is "SANDISK was unplugged", in Turkish "SANDISK bağlı değil": the board's "bağlantısı kesildi" (the card's title) leaves a
long drive name no room in a toast.

**A job that stopped** (`reason`, on its row and as the first line of its result)

| Code | EN | TR |
|---|---|---|
| cancelled | Stopped. 40 games were moved. | Durduruldu. 40 oyun taşındı. |
| `interrupted` | The console was turned off before it was done. | Bitmeden konsol kapandı. |
| `drive-gone` | The drive was unplugged. 40 games were moved. | Sürücünün bağlantısı kesildi. 40 oyun taşındı. |
| `drive-read-only` | The drive can't be written to any more. | Sürücüye artık yazılamıyor. |
| `helper-failed` | The search stopped unexpectedly. Try again. | Arama beklenmedik şekilde durdu. Yeniden deneyin. |
| `collection-failed` | The game library couldn't be saved. Restart the console, then try again. | Oyun kitaplığı kaydedilemedi. Konsolu yeniden başlatıp deneyin. |

**Words of states without a board:** a move that ended early "The move did not finish" / "Taşıma tamamlanmadı", one that moved nothing "No games moved" / "Hiç oyun taşınmadı"; a result
that is no longer kept "This result is no longer kept." / "Bu sonuç artık saklanmıyor."; the notification of the end "To SANDISK · 4 not moved" /
"SANDISK sürücüsüne · 4 taşınmadı", "SANDISK · 3 not added" / "SANDISK · 3 eklenmedi", with "Details" / "Ayrıntılar"; menu "Stop looking" / "Aramayı durdur"; after it the toast "Stopped. 3 games were
added." / "Durduruldu. 3 oyun eklendi."; a search that did not end "The search did not finish" / "Oyun araması tamamlanmadı"; a
drive that is away "Plug it in to play them" / "Oynamak için takın"; while a drive is set up "This can take a few minutes. Keep
the drive connected." / "Bu birkaç dakika sürebilir. Sürücüyü çıkarmayın."; on the remove card "Use the drive for games again to
add them back." / "Yeniden eklemek için sürücüyü tekrar oyunlar için kullanın."; the menu's row to stop, in Turkish "Kullanmayı
bırak…"; ejecting during a check "SANDISK is being
searched for games" / "SANDISK sürücüsünde oyun aranıyor", "Keep looking" / "Aramaya devam et"; several open games
"3 games are open" / "3 oyun açık"; no drive for an app's add request "No drive to use. Connect a USB drive." /
"Kullanılacak sürücü yok. Bir USB sürücü takın."; toast after Stop moving "SANDISK: move stopped" / "SANDISK: taşıma
durduruldu"; a folder that is gone while the drive is there "This game is no longer on SANDISK." / "Bu oyun artık
SANDISK sürücüsünde değil." (Delete works then).

## Questions for the owner

1. **May a game that is open be moved?** Recommended: no. The card names the app to close (`Move-open`).
2. **A drive is pulled while its game runs: a card over the game, or only a toast?** Recommended: the card
   (`Pulled-game`). It interrupts, but the player may lose progress.
3. **Not enough room for everything: refuse, or move what fits?** Recommended: refuse, nothing starts (`Move-room`).
4. **Who may add or remove a drive in Settings?** Recommended: an admin; a standard profile with an admin's PIN, a guest
   doesn't see it. Removing changes every profile's library.
5. **A Storage tab in the ROM Manager, or a group in its Settings tab?** Recommended: the tab (`Rm-storage`).

## Gaps

Contract:

- `CountMove` (RUY-2290, RUY-2307, built) has `need`, the room to compare with a location's `free`, and `from` (one location, or several) for "from this console", and its `entries` and
  `bytes` leave out the games counted in `away`, as the boards assume. It also counts `readonly`, the games on a drive
  that cannot be written to, and `away` has those whose folder is gone from a connected drive. No board has words for either;
  the built card says both in a line of its own (`04-design-system.md` 5.18).
- `ShowImport` (RUY-2058) must also open the result of a move or a check: an app never gets `JobProblems`.
- A check's problem can name a 32-character folder. The sheet then says "A PlayStation game"; the first file's name
  from the service would be better.
- `twin` doesn't say which drive it copies, and `Eject` answers `busy` without saying who holds the drive: the shell has
  to ask `HeldOpen`, then `ManageList` with those ids and the drive's `location`, and look at the running jobs.
- The library's record has the location's id (RUY-2329) and no drive name: the shell joins it with `ListLocations`. A
  location's name is the label it had when it was added; two drives can have the same one, and `size` tells them apart.
- More than 500 single games can't be chosen at once. "All games" goes by filter and has no limit.

Components:

- `GlassSheet`, `DialogCard`, `OptionsMenu`, `SettingRow`, `RomJobRow` and the toast are enough; no new token.
- The row with a bar in Storage (`UsageRow`) is written inside `StoragePane.qml`. 7a needs it a second time there; it
  isn't a kit part.
- The icon subset has no `eject` glyph. The boards use `usb`.
- The ROM Manager's state panel as built has a "Details: failed" line. `Rm-storage-failed` leaves it out, as no code is
  to be on screen; the Storage tab as built leaves it out (RUY-2298), the other pages still have it.
- At 200 % the move card is full: the sentence on how a move works is left out there (`Move-tr-200`). With an app's name
  or a drive name that takes a third line it has to scroll.
