# ROM import results, files that need a system, and copies

Boards for three tickets, designed by RUY-2058 (2026-12-23). **Nothing here is built.** The behaviour and
the numbers are in `docs/specs/04-design-system.md` §5.6 ("The result of an import", "Files that need a
system", "A copy of a game you have"); this file lists the boards, every state's focus and Back, and the
contract text the build tickets need.

This folder is **not on claude.ai**: it was drawn in the repo and extends the "RuyaOS ROM Manager" and
"RuyaOS ROM Door" canvases. When it is put on a canvas, its row in `docs/design/README.md` gets that URL.

## Boards

`Main.dc.html` draws every state (props `state`, `lang` en or tr, `size` 100 or 200, `theme`). Each other
board is one state; `-tr` is Turkish, `-720` a 1280 x 720 screen, `-200` UI size 200 %. To see them
without the Claude Design runtime: `node render.js <png folder> [board ...]` (headless Chrome, the kit's
fonts, no network).

| Page | Boards | Ticket |
|---|---|---|
| 1 The result of an import | `Result-few`, `-none`, `-many`, `-reasons` (all 11 sentences, a tall board), `-zero`, `-failed`, `-loading`, `-error`, `-gone`; `Preview-unchecked`; `Import-tab`, `Import-tab-refused` | RUY-2058 |
| 2 Files that need a system | `Systems-row`, `Systems-row-only`; `Needs-list`, `-some`, `-all`, `-pick-one`, `-pick`, `-working`, `-done`, `-long`, `-standard`, `-busy`, `-delete`, `-loading`, `-error`, `-empty` | RUY-1872 |
| 3 You already have this game | `Twin-one`, `Twin-several`, `Twin-game-page` | RUY-2086 |

## Focus and Back

| State | Focus starts on | B |
|---|---|---|
| Result with rows | the first row (Up and Down scroll, A does nothing) | closes the sheet, focus back on the row that opened it |
| Result without rows, no longer listed | Close | the same |
| Result, loading | the sheet itself, no ring; then as above | the same |
| Result, error | Try again (Right: Close) | the same |
| Import tab, refused | stays on the job's row, caption under it | as built |
| Systems tab with the row | the first tile, as built (Up: the row, Up again: the tab pill); with no games: the row | as built |
| Files that need a system | the first file ("All files" is one row up) | back to the Systems tab, focus on the row |
| The same, a button focused | Right from any row, or Down from the last one, reaches Choose a system; Left goes to Delete…; Up goes back to the row it came from | the same |
| Which system is it? | the first system; after a refusal the one just tried | closes the picker, focus on Choose a system |
| Working… | stays on the system chosen; A does nothing | closes the picker; the answer still arrives on the page |
| Some files are copies | Delete… | back to the Systems tab |
| The shell's delete card | Cancel, as built | cancels, focus on Delete… |
| Every file filed or deleted | the page closes; focus on the tile of that system, else the first tile | |
| Loading, empty | the tab pill | back to the Systems tab |
| Error | Try again | back to the Systems tab |

## Contract text (a proposal: the XML is not changed)

### 1. Give files a system (`org.ruyaos.GameData1`), RUY-1872 and RUY-2086

One batch call for one file or many. It takes the place of FixMatch's `system` key, so there is one way to
do it, and the page never makes a call per file.

```xml
<!-- Files the entries `ids` (1 to 500, each once) under `system` (an id of systems.toml), each
     entry whole or not at all, as FixMatch's `system` did. An entry that is not filed stays as it
     is and is one record of `kept`:
       id          s  the entry
       reason      s  "duplicate": another entry of `system` has exactly the same member sha1s;
                      "not-found": no entry has that id
       twin        s  "duplicate" only: the id of that other entry
       twin_title  s  "duplicate" only: its display title
     Of two entries in `ids` with the same members the first is filed and the second is its
     duplicate. "ok" with a `kept` that is not empty is a normal answer: the others are filed and
     go out in one EntriesChanged. Any other status has filed nothing, except "failed", which can
     come after some: list the entries again. While a job or another change runs it is "busy".
     Statuses: "ok", "invalid-argument", "busy", "failed". -->
<method name="SetSystem">
  <arg name="ids" type="as" direction="in"/>
  <arg name="system" type="s" direction="in"/>
  <arg name="status" type="s" direction="out"/>
  <arg name="kept" type="aa{sv}" direction="out"/>
</method>
```

`RomsManage` (Platform1) forwards it with the same arguments, plus "not-allowed" for a profile that is not
an admin, tagged `org.ruyaos.Stability=experimental`.

The smallest alternative: FixMatch answers a new status "duplicate" with a new out argument `twin s`. It
is less work, but 22 files are then 22 calls and 22 `EntriesChanged`.

### 2. Open an import's result (`org.ruyaos.Platform1`, `RomsManage`), RUY-2058

The file names are the shell's (`JobProblems` is not forwarded), so the ROM Manager asks the shell to show
them, as it does for an import.

```xml
<!-- Asks the shell to show the result of the finished job `job` over the caller: its counts and the
     files it did not add. The names are not told to the app. For the profile that started the job,
     or an admin, as CancelJob. ManageResponse of `request` is "ok" when the player closes it.
     Statuses: "ok", "not-allowed", "not-found" (no such job, or it is still running), "busy" (another
     request is open), "failed". -->
<method name="ShowImport">
  <annotation name="org.ruyaos.Stability" value="experimental"/>
  <arg name="job" type="s" direction="in"/>
  <arg name="status" type="s" direction="out"/>
  <arg name="request" type="s" direction="out"/>
</method>
```

The shell gets it as a `ManageRequest` with the action "show-import" and the argument `job`.

Both change what an app can reach: the architect decides them before a build.
