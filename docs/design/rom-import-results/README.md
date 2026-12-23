# ROM import results, files that need a system, and copies

Boards for three tickets, designed by RUY-2058 (2026-12-23). **Pages 2 and 3 are built** (RUY-1872 with
RUY-2086); page 1 is not. The words changed after the UX review: the row, the resting line and the line
in the question are the spec's, not the boards'. The behaviour and
the numbers are in `docs/specs/04-design-system.md` §5.6 ("The result of an import", "Files that need a
system", "A copy of a game you have"); this file lists the boards, every state's focus and Back, and the
contract text the build tickets need.

This folder is **repo only**: it was drawn here and is on no canvas on claude.ai. It extends the boards of
`rom-manager/` and `rom-door/`.

## Boards

`Main.dc.html` draws every state (props `state`, `lang` en or tr, `size` 100 or 200, `theme`). Each other
board is one state; `-tr` is Turkish, `-720` a 1280 x 720 screen, `-200` UI size 200 %. To see them
without the Claude Design runtime: `node render.js <png folder> [board ...]` (headless Chrome, the kit's
fonts, no network).

| Page | Boards | Ticket |
|---|---|---|
| 1 The result of an import | `Result-few`, `-few-standard` (no admin), `-none`, `-many`, `-reasons` (all 11 sentences, a tall board), `-zero`, `-failed`, `-loading`, `-error`, `-gone`; `Preview-unchecked`; `Import-tab`, `Import-tab-refused` | RUY-2058 |
| 2 Files that need a system | `Systems-row`, `Systems-row-only`; `Needs-list`, `-some`, `-all`, `-pick-one`, `-pick`, `-pick-all`, `-confirm`, `-working`, `-failed`, `-done`, `-long`, `-standard`, `-busy`, `-delete`, `-loading`, `-error`, `-empty` | RUY-1872 |
| 3 You already have this game | `Twin-one`, `Twin-several`, `Twin-delete`, `Twin-game-page` | RUY-2086 |

## Focus and Back

| State | Focus starts on | B |
|---|---|---|
| Result with rows | the first row (Up and Down scroll, A does nothing) | closes the sheet, focus back on what opened it (the notification, the Downloads row or the job's row) |
| Result without rows, no longer listed | Close | the same |
| Result, loading | the sheet itself, no ring; then as above | the same |
| Result, error | Try again (Right: Close) | the same |
| Import tab, refused | stays on the job's row, caption under it | as built |
| Systems tab with the row | the first tile, as built (Up: the row, Up again: the tab pill); with no games: the row | as built |
| Files that need a system | the first file ("All files" is one row up); at 200 % "All files" | back to the Systems tab, focus on the row |
| The same, a button focused | with a file chosen only: Right from any row, or Down from the last one, reaches Choose a system; Left goes to Delete…; Up goes back to the row it came from | the same |
| Which system is it? | the system last chosen on this visit, else the first row; after a refusal the one just tried; LB and RB jump by group, then by initial letter | closes the picker, focus on Choose a system |
| Add 22 files to …? | Cancel | back to the picker, on that system |
| Working… | stays on the system chosen; A does nothing | closes the picker; the answer still arrives on the page |
| Some files could not be filed | Choose a system | back to the Systems tab |
| Some files are copies, none failed | Delete… | back to the Systems tab |
| The shell's delete card | Cancel, as built | cancels, focus on Delete… |
| Every file filed or deleted | the page closes; focus on the tile of that system, else (the last ones were deleted) the first tile; a player on the tab pill stays there | |
| Loading, empty | the tab pill; loading: the list takes it when the files come | back to the Systems tab |
| Error | Try again | back to the Systems tab |

## Contract text (decided: ADR-048 A36; the XML is changed by the build tickets)

### 1. Give files a system (`org.ruyaos.GameData1`), RUY-1872 and RUY-2086

```xml
<!-- Files the entries `ids` (1 to 500, each once) under `system` (an id of systems.toml), each
     entry whole or not at all; the one way to give a system (ADR-048 A36). An entry already under
     it is neither changed nor in `kept`. `kept` has one record per entry not filed, in the order
     of `ids`:
       id          s  the entry
       reason      s  "duplicate": an entry of `system` has exactly the same member sha1s (a disc
                      whose whole set is there is no duplicate and is filed, A28 point 3);
                      "not-found": no entry has that id;
                      "failed": its folder could not be moved
       twin        s  "duplicate" only: the id of that other entry (the lowest, when several)
       twin_title  s  "duplicate" only: its display title
     Of two entries in `ids` with the same members the first is filed and the second is its
     duplicate; if the first fails, the second takes its reason. One plan in pending.json, one
     index write, one EntriesChanged. "failed": the index was not written and the folders went back,
     or that could not be confirmed: list the entries again. While a job or another change runs it
     is "busy". Statuses: "ok" (also with a `kept`), "invalid-argument" (nothing changed), "busy",
     "failed". -->
<method name="SetSystem">
  <arg name="ids" type="as" direction="in"/>
  <arg name="system" type="s" direction="in"/>
  <arg name="status" type="s" direction="out"/>
  <arg name="kept" type="aa{sv}" direction="out"/>
</method>
```

`RomsManage` (Platform1) has the same method, `org.ruyaos.Stability=experimental`, with the door's own
statuses besides: "not-an-app", "not-allowed" (not a manager, or the profile is no admin) and
"rate-limited" (a call takes one token). FixMatch loses its `system` key ("invalid-argument").
`security-baseline.json` gets `SetSystem` in `method_callers`. *Built (RUY-1872): the binding text is now
the one in `api/dbus/`.*

### 2. Open an import's result (`org.ruyaos.Platform1`, `RomsManage`), RUY-2058

```xml
<!-- Asks the shell to show the result of the finished import `job` over the caller: its counts and
     the files it did not add. Neither the answer nor ManageResponse carries a name or a count. For
     a job the caller's profile started (never a guest's), or an admin any. The shell shows it only
     over the asking app and only while that app is in front; otherwise ManageResponse of `request`
     is "failed" and nothing waits. It is "ok" when the player closes it.
     Statuses: "ok", "not-an-app", "invalid-argument", "not-allowed" (another profile's job),
     "not-found" (unknown, not finished, cancelled, or no import), "busy" (another request is open),
     "rate-limited", "failed". -->
<method name="ShowImport">
  <annotation name="org.ruyaos.Stability" value="experimental"/>
  <arg name="job" type="s" direction="in"/>
  <arg name="status" type="s" direction="out"/>
  <arg name="request" type="s" direction="out"/>
</method>
```

"show-import" joins the actions of `ManageRequest`, its argument `job`.

### 3. The order of `JobProblems` (`org.ruyaos.GameData1`), RUY-2058

Its comment says "the problems first, then the games that were there already …, each in the job's order".
It becomes: "the problems with the reason "no-space" first, then the other problems, then the games that
were there already …, each in the job's order, the first 16 in all". The service has to keep the 16 by
that order while the job runs, not sort the 16 it happened to keep. This amends ADR-048 A21.7 point 3.
