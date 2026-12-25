# Draft tickets (RUY-2240)

For the lead to file after the owner's approval. All three: `area:shell`, builder, parent RUY-1420. Each reads
`README.md` (decisions, copy) and the spec sections made from `spec-proposal.md`.

**Order:** 7a after ROM drives 5 (else a removed drive can't be added again). 7b after 7a (it uses the same card), 4b
and 6 (RUY-2290). 7c after 7b, and after RUY-2290 for the app's three methods. 7b and 7c depend on the contract
gaps in the README: `from` in `CountMove` (7b) and `ShowImport` for moves and checks (7c).

## 7a. Settings > Storage: use a drive for games, stop using it

**Goal.** A player can keep games on a drive, sees what is on it, and can stop using it.

**Criteria**

- [ ] The menu, the rows and the note of each `LocationDrives` state are as in the boards `Storage*`; a failed call shows no
      "Use for games…" and its sentence.
- [ ] A location that is away has its row and can be removed.
- [ ] Add: card, "Setting up…" while the call runs (a call over 30 s doesn't time out in the shell), a sentence for each
      status, Try again only where the table says so.
- [ ] Remove: card, a sentence for each status. Cancel has the first focus on both.
- [ ] A check shows its progress, can be stopped, and its problems open in the result sheet with a sentence per code.
- [ ] Admin, standard (admin's PIN) and guest behave as in the spec.
- [ ] Tests for every state and status on the mock; screenshots EN and TR, 720p, 150 %.

**Files.** `shell/qml/StoragePane.qml`, `ImportSheet.qml`, `ManageConfirm.qml` (or one new card beside it),
`shell/src/gamedata/*` (ListLocations, LocationDrives, AddLocation, RemoveLocation, check jobs, mock),
`shell/kit/qml/ImportWords.qml`, translations, `shell/CMakeLists.txt`, specs 02 and 04.

## 7b. The move card, its job, eject and unplug

**Goal.** Moving games is asked once in plain words, can be followed and stopped; taking a drive away never comes as a surprise.

**Criteria**

- [ ] An app's `Move`, `AddLocation` and `RemoveLocation` open the shell's cards (`Move*`, `Add*`, `Remove`), one at a
      time, only for the app in front.
- [ ] Not enough room and an open game leave no way to start; nothing to move shows no card.
- [ ] Move and check have a row on Downloads and in the Hub with progress, menu, stop, end and reason; the notification's
      Details opens the result sheet.
- [ ] Eject asks when a game is open or a job runs, names the game, and ejects only after it has ended. Another profile's
      game has no close button.
- [ ] A pull shows the card while its game runs, else one toast. Never both, and never two toasts.
- [ ] Card and page name the drive; pull and return change cards in place: order, scroll and focus stay (a test for each).
- [ ] A `scripts/vm-*-check.sh` for eject with an open file and with a running move; a real pull is a Dell check.

**Files.** `shell/qml/RomDoorHost.qml`, `RomDoorDialog.qml`, `StoragePane.qml`, `LibraryCardState.qml`, `GamePageText.qml`,
`GamePageJob.qml`, `NamedToasts.qml`, the Downloads page and the Hub's row, `shell/src/gamedata/*`, `shell/src/storage/*`,
the library model, translations, specs 02 and 04.

**Size.** The largest of the three. If it has to be split: the cards and the job first, then eject, pull and library.

## 7c. ROM Manager: Storage, choosing and moving

**Goal.** The ROM Manager shows where the games are and moves one, several, a system or all of them.

**Criteria**

- [ ] The Storage tab with present, away and read-only places, empty, loading and failed; "Use a drive for games…" calls
      `AddLocation` without telling the app about drives.
- [ ] A place's page lists its games (`ManageList` with `location`); away: pills, Move and Delete dimmed with the reason.
- [ ] Choosing: single games up to 500, "All games" of a place or a system by filter; an away game can't be chosen.
- [ ] Choose where shows free space and why a place can't take them; "Another drive…" adds one and comes back.
- [ ] "Stored on" moves one game. A game on an away drive can't be deleted; one whose folder is gone from a present
      drive can.
- [ ] Every refusal has its sentence in the app; Details opens the shell's result sheet; Stop asks first.
- [ ] The Storage group leaves the Settings tab. Works on a console without the new methods (the tab isn't shown).
- [ ] Tests on the mock for each state; screenshots EN and TR, 720p, 200 %.

**Files.** `apps/rom-manager/qml/RomManagerApp.qml`, new `RomStoragePage.qml`, `RomPlacePage.qml`, `RomMovePage.qml` and
`RomTargetSheet.qml`, `RomGamePage.qml`, `RomSystemPage.qml`, `RomSettingsPage.qml`, `RomJobRow.qml`, `RomCancelDialog.qml`,
`RomNeedsPage.qml` (share its list and footer, don't copy them), `shell/kit/platform/RomsManage.*` and its mock, the app's
`i18n` and `tests`, specs 02 and 04.
