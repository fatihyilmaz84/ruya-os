# Case files of the slot format

Every reader of a save slot ([`08-saves.md`](../../../docs/specs/08-saves.md) section 2.2) must pass these cases. There are two readers: the library a game copies, `samples/ruya-saves/ruya-saves.c` (its `make test` runs them with `tests/run-cases.py`), and the console's own.

| File | What is in it |
|---|---|
| `whole.json` | Slots as the library writes them, and what a reader must take as well |
| `cut.json` | What a write that was cut leaves, step by step, and what clearing up leaves of it |
| `damaged.json` | Bytes, keys and values that are wrong |
| `hostile.json` | Links, folders and pipes in place of files, files that are too big, keys given twice, numbers above 2^53, a `format` nobody knows |

A file is one object: `about`, and `cases`, a list. A case is one slot folder and what a reader says of it:

| Key | Meaning |
|---|---|
| `name` | What the case is |
| `kind` | `save` or `state`: under which folder the slot lies |
| `accepts` | The `compat` ids the reader can load; none when absent |
| `files` | The files of the slot folder by name. A value has one of: `json` (the object, written as UTF-8 JSON; with `pad_to`, spaces after it up to that many bytes), `text` (these characters as UTF-8), `hex` (these bytes), `link` (a symbolic link to that name), `folder` (an empty folder), `fifo` (a named pipe) |
| `folder` | `link`: the slot folder itself is a symbolic link to a folder with these files |
| `read` | What reading the slot gives, below |
| `data` | The bytes it gives, as text; only with `current` and `previous` |
| `list` | What a list of the slots says of it, or `null` when the slot is not listed. Only the keys that are there are compared. `game_title` and `system` are for a reader that shows them (the console); the library does not give them to a game. `console_title` is the title for a reader with all the rules of `text::check_plain`, where it differs from `title`: see below |
| `left` | The names that are left in the folder after the leftovers of a cut write are cleared |

| `read` | The library's answer | Meaning |
|---|---|---|
| `current` | `0` | The last save |
| `previous` | `1` | The last save is damaged, this is the one before it |
| `missing` | `-ENOENT` | There is no save |
| `damaged` | `-EBADMSG` | Nothing whole is there |
| `unsupported` | `-ENOTSUP` | Another version made it: its `compat` or its `format` does not fit |
| `refused` | `-EIO` | The slot's folder is not a folder of its own (a link) |

A text that breaks the rules of a `title` or `progress` never makes a slot damaged: it reads as if it were absent (`null` in `list`). **The two readers differ in one place:** the library checks the characters of a text, the console also where marks, joiners and selectors stand (`text::check_plain`). A text that only those placement rules refuse is given to the game and is absent in the console; such a case has `console_title`.

Whether a save **fits** is looked at before its bytes: a last save that does not fit is `unsupported`, also when its bytes are damaged, and the one before it is not given in its place.
