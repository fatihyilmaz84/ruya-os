# Engines: Unity and Godot with C#

Saves and ROMs from a game made in an engine. [`sdk/csharp/Ruya.cs`](../../sdk/csharp/Ruya.cs) (CC0, *experimental*) is one C# file that calls the C library [`libruya`](../../sdk/README.md): you copy the file into your project, you ship `libruya.so` with your game, and there is nothing else to install. It needs C# 9 and .NET Standard 2.1.

*Not verified: Unity as a whole, the Godot export on a console, and the places for `libruya.so` below. [What is unverified](#what-is-unverified) has the list.*

## Where the two files go

Build the library on a Linux PC (or in a container), with a C compiler and `make`:

```sh
make -C sdk
cp -L sdk/build/libruya.so libruya.so
```

Build it on a distribution that is not newer than your game's Flatpak runtime (`org.freedesktop.Platform`), or the library may need a C library that the runtime does not have.

| Engine | `Ruya.cs` | `libruya.so` |
|---|---|---|
| Unity | `Assets/Scripts/Ruya.cs` | `Assets/Plugins/x86_64/libruya.so`, set to Linux x86_64 only |
| Godot with C# | anywhere in the project: it is compiled into your assembly | after the export, into the `data_<project>_linuxbsd_x86_64/` folder beside your assemblies |

The library must have exactly this name. `LD_LIBRARY_PATH` cannot point to it from a `.play`: the console refuses it in `run.env`.

GDScript cannot call the library yet (a GDExtension is planned). A GDScript game's own `user://` files work as on any Linux, and are not save slots.

## The calls

```csharp
using System.Threading.Tasks;
using Ruya;

public class Example
{
    Saves saves;
    RomAsk ask;
    Rom rom;
    public bool MaySave; // false: ask the player before you write

    public byte[] Load()
    {
        if (Saves.Open(null, out saves) != RuyaResult.Ok)
            return null;
        var result = saves.Read(SaveKind.Save, "slot1", out var data);
        MaySave = result == RuyaResult.Ok || result == RuyaResult.NotFound;
        return data;
    }

    // From a worker thread: a write waits for the disk.
    public Task<RuyaResult> Save(byte[] data) =>
        Task.Run(() => saves.Write(new SaveInfo { Slot = "slot1", Title = "Harbour gate" }, data));

    // Once, at the start: the ROM the player started the game with, or the console's picker.
    public void AskForRom() => Roms.StartedOrPick("snes", out ask);

    // Once per frame.
    public void Update()
    {
        if (ask == null || ask.Poll() == RuyaResult.Pending)
            return;
        if (ask.Take(out rom) == RuyaResult.Ok && rom.Path(out var path) == RuyaResult.Ok)
            Play(path);
        ask.Dispose(); // no new ask by itself: wait for a button
        ask = null;
    }

    void Play(string path)
    {
        // your core loads the file; when it is done with it: rom.Dispose()
    }
}
```

- **An expected outcome is a `RuyaResult`,** with the names of the C errors ([ROMs](roms.md#quick-start), [Saves and data](saves-and-data.md#save-slots-with-ruya-saves-experimental)); an exception is a mistake in your program. An error without a name keeps its number.
- **Start a new game by itself only after `NotFound`.** After another error there may be a save you did not load.
- **Write from a worker thread, poll once per frame,** and never ask for a ROM again by yourself. `Unavailable` (the drive is away): keep the ask, and when the player presses "Try again" call `Roms.Open(ask.Info, out again)`.
- **Dispose a ROM as soon as you can:** an open one blocks Eject. Its path dies with it.
- **In your editor on Windows** there is no `libruya.so`: every call answers `NotOnRuyaOS` and nothing throws. So keep a way for your game to run without a save, or with your own file.
- **On a Linux PC** saves work as on the console, in `$XDG_DATA_HOME/saves`. Set `XDG_DATA_HOME` before your game starts: in .NET, `Environment.SetEnvironmentVariable` does not reach the library. For the ROM door's answers there is the [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console).

## From a Linux export to a `.play`

1. Export for **Linux x86_64** (Unity: Build Settings, Linux; Godot: a "Linux" export preset, with a .NET build of the editor).
2. `ruya-pack init mygame --id com.example.mygame --name "My Game"`, then copy the whole export into `mygame/payload/`, with `libruya.so` where the table says.
3. In `play.json`: `run.runner` is `native`, `run.command` starts your program, such as `["${payload}/MyGame.x86_64"]`.
4. Set what your game uses:

| Your game | `play.json` |
|---|---|
| Uses a controller | `permissions.input`: `controllers` |
| Saves with `Ruya.cs` | no permission; `data.saves`: `["data:saves", "data:states"]`, so that the console knows what to back up |
| Is a port that needs the player's ROM | [`requires.rom`](play-packages.md#ports-that-need-the-players-rom); then `${rom}` in `run.command` and `Roms.FromPath`, or `Roms.Hash` |

An emulator that shows the console's picker or a list is a Flatpak with `--system-talk-name=org.ruyaos.Platform1` ([ROMs](roms.md#what-your-app-needs)), not a `.play`.

5. `ruya-pack build`, `keygen` and `sign` ([From an empty folder to a signed package](play-packages.md#from-an-empty-folder-to-a-signed-package)), then install it from a USB drive.

[`samples/godot-saves`](../../samples/godot-saves/README.md) is a Godot project that counts presses in a save slot, with its export preset and `play.json`. It has not been built or run yet.

## Other languages

Any language that can call C can use `libruya`. One line each, run by the SDK's test; each prints `0`.

Python:

```python
import ctypes
print(ctypes.CDLL("libruya.so").ruya_saves_open(None, None, ctypes.byref(ctypes.c_void_p())))
```

Rust (`rustc -L <folder of libruya.so>`):

```rust
#[link(name = "ruya")] extern "C" { fn ruya_saves_open(game: *const u8, options: *const u8, saves: *mut *mut u8) -> i32; }
fn main() { println!("{}", unsafe { ruya_saves_open(std::ptr::null(), std::ptr::null(), &mut std::ptr::null_mut()) }); }
```

## What is unverified

- **Unity, as a whole:** nobody with a licence has tried it. `Ruya.cs` compiles as C# 9 for .NET Standard 2.1; that it works under Unity's Mono and IL2CPP is not tested.
- **The Godot export:** no export of a Godot game with `Ruya.cs` has been started on a console or in a virtual machine, and `samples/godot-saves` has not been compiled.
- **Where each engine looks for `libruya.so`** (the table above).
- **The pad's device path:** whether Unity or Godot tells a game which device file a pad is. The console's players and input calls need it; `Ruya.cs` does not have them yet.

## Sources

Checked on 2026-12-29 against: `sdk/csharp/Ruya.cs` and its test `sdk/csharp/tests/run.sh`, `sdk/ruya-saves.h`, `sdk/ruya-roms.h`, [Play packages](play-packages.md). Nothing here was checked against Unity or a Godot export.
