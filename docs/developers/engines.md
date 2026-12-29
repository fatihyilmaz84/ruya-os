# Engines: Unity and Godot with C#

Saves, ROMs, who is playing, "save now" when the console closes the game, and the seat of a controller, from a game made in an engine. [`sdk/csharp/Ruya.cs`](../../sdk/csharp/Ruya.cs) (CC0, *experimental*) is one C# file that calls the C library [`libruya`](../../sdk/README.md): you copy the file into your project, you ship `libruya.so` with your game, and there is nothing else to install. It needs C# 9 and .NET Standard 2.1: Unity 2021.2 or newer.

*Godot 4.8 with C# was run in a `.play` on RuyaOS 0.0.137, in a virtual machine ([what was proven](#what-was-proven)). Unity as a whole is not verified ([the list](#what-is-unverified)).*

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
| Godot with C# | anywhere in the project: it is compiled into your assembly | after **every** export, into the `data_<project>_linuxbsd_x86_64/` folder beside your assemblies. Beside the program it is **not** found |

The library must have exactly this name. `LD_LIBRARY_PATH` cannot point to it from a `.play`: the console refuses it in `run.env`.

GDScript cannot call the library yet (a GDExtension is planned). A GDScript game's own `user://` files work as on any Linux, and are not save slots.

## The calls

```csharp
using System.Collections.Generic;
using System.Threading.Tasks;
using Ruya;

// Not a MonoBehaviour or a Node: call Start, Load, Save, AskForRom, Update, TryAgain,
// UpdatePlayers and MustQuit from yours.
public class Example
{
    Saves saves;
    RuyaResult loaded = RuyaResult.Invalid; // Load was not called
    RomAsk ask;
    Rom rom; // kept in a field while the core uses its path
    public bool DriveAway; // show a button "Try again"
    public string Playing;
    readonly RuyaPlayers players = new RuyaPlayers();
    readonly uint[] people = new uint[RuyaPlayers.Max]; // whose score it is; 0: nobody's yet
    public readonly int[] Scores = new int[RuyaPlayers.Max];
    public readonly List<(int Slot, int Score)> Results = new List<(int, int)>(); // of who plays no more

    readonly Lifecycle life = new Lifecycle();
    Task saved; // the last save is under way, or done

    // Once, first of all: without it a SIGTERM ends a .NET program at once. Look at the answer when you test on
    // the console: only after Ok does a SIGTERM count as Stopping.
    public RuyaResult Start() => Lifecycle.CatchSigterm();

    public byte[] Load()
    {
        if (saves == null)
            loaded = Saves.Open(null, out saves); // one Saves for the game
        if (saves == null)
            return null; // NotFound here: there is no data folder, so do not write either
        loaded = saves.Read(SaveKind.Save, "slot1", out var data);
        return data;
    }

    // Returns at once; Close waits for it. Look at the result: the player must know of a save that failed.
    // Do not call it again while the last task runs: each call keeps its copy until it is written.
    public Task<RuyaResult> Save(byte[] data)
    {
        // After another result there may be a save you did not load: ask the player first.
        if (saves == null || (loaded != RuyaResult.Ok && loaded != RuyaResult.NotFound))
            return Task.FromResult(loaded);
        return saves.WriteAsync(new SaveInfo { Slot = "slot1", Title = "Harbour gate" }, data);
    }

    // Once, at the start: the ROM the player started the game with, or the console's picker.
    public void AskForRom() => Roms.StartedOrPick("nes", out ask);

    // Once per frame.
    public void Update()
    {
        if (ask == null)
            return;
        var result = ask.Poll();
        if (result == RuyaResult.Pending)
            return;
        if (result == RuyaResult.Ok)
            result = ask.Take(out rom);
        if (result == RuyaResult.Unavailable)
        {
            DriveAway = true; // keep the ask for "Try again"
            return;
        }
        // Path may wait for a disk, once: you load here anyway.
        if (result == RuyaResult.Ok && rom.Path(out var path) == RuyaResult.Ok)
            Play(path);
        ask.Dispose(); // no new ask by itself: wait for a button
        ask = null;
    }

    // Only from the button.
    public void TryAgain()
    {
        var info = DriveAway ? ask.Info : null;
        if (info == null || Roms.Open(info, out var again) != RuyaResult.Ok)
            return;
        ask.Dispose();
        ask = again;
        DriveAway = false;
    }

    void Play(string path)
    {
        Playing = path; // your core loads the file here
    }

    // Once per frame. Then draw players.All, each in their Color with their number: there is always somebody.
    public void UpdatePlayers()
    {
        if (!players.Update())
            return;
        foreach (var player in players.All)
        {
            int seat = player.Slot - 1;
            if (people[seat] == player.Person)
                continue;
            // Another person may sit here now: they start at zero, and the old score stays as a result.
            if (Scores[seat] != 0)
                Results.Add((player.Slot, Scores[seat]));
            people[seat] = player.Person;
            Scores[seat] = 0;
        }
    }

    // Once per frame, also while you load. True: the console closes your game and all is written, so
    // call Close and quit. `data` is what you would save now.
    public bool MustQuit(byte[] data)
    {
        life.Update();
        if (life.Stopping && saved == null)
        {
            Save(data); // it writes nothing when your save was not loaded: that would replace it
            saved = life.Saved(saves); // it waits for the write, not your thread
        }
        return saved != null && saved.IsCompleted;
    }

    // Before the program ends, when the core has unloaded. It waits for a save still under way.
    public void Close()
    {
        rom?.Dispose();
        ask?.Dispose();
        saves?.Dispose();
    }
}
```

- **An expected outcome is a `RuyaResult`,** with the names of the C errors ([ROMs](roms.md#quick-start), [Saves and data](saves-and-data.md#save-slots-with-ruya-saves-experimental)); an exception is a mistake in your program. An error without a name keeps its number.
- **Start a new game by itself only after `NotFound`.** After another error there may be a save you did not load.
- **Save with `saves.WriteAsync`** and look at its result: `Write` makes your thread wait for the disk. The writes and removes of one `Saves` go one after another in the order you make them, and `Read`, `List` and `Dispose` wait for them. So keep one `Saves`, and **dispose it before your program ends**: a write still under way is lost otherwise.
- **The queue has a cost:** each `WriteAsync` keeps a copy of the data until it is written, without a limit, and `Dispose` waits for all of them. Start no new save of a slot while its last one runs: keep the newest data and write that afterwards.
- **When the player closes your game** ([the chapter](fullscreen-and-lifecycle.md#quick-start-save-when-you-are-closed)): keep one `Lifecycle` and call `Update` once per frame, also while you load. On `Stopping` ask for your last write, call `Saved` with every `Saves` you use, and quit when its task has ended, as `MustQuit` above does; in Godot that is `GetTree().Quit()` in `_Process` ([`Main.cs` of the sample](../../samples/godot-saves/Main.cs)). `Saved` waits for the writes, not your thread, and only then tells the console to go on. You have 5 seconds; then the player is offered Force quit. **Stopped before your save was loaded? Write nothing:** call `Saved` and quit, or a new game's data replaces the player's save (`Save` above looks at `loaded`). Pass `null` to `Saved` when you write only files of your own, and have them on the disk before. Still save when something important happens: a crash, Force quit and a power cut give no notice.
- **Call `Lifecycle.CatchSigterm()` once, at the start.** The console also sends a `SIGTERM`, and a .NET program that does not take it ends at once, without `Dispose`. After the call it counts as `Stopping`, and your game must quit by itself. In Unity it may answer `Busy` (the engine has the signal already); that is not verified, and `Stopping` from the console arrives all the same.
- **The console tells only a game that asks:** a `.play` with [`permissions.platform: ["lifecycle"]`](play-packages.md#asking-to-be-told-when-you-are-paused-or-closed), a Flatpak with `--system-talk-name=org.ruyaos.Platform1`. Without it only the `SIGTERM` comes.
- **In Godot, do not leave a save for the way out.** Up to console image 0.0.137 Close app also ends the sandbox's D-Bus proxy (RUY-2491: fixed in the code, the check on a booted console is pending), and Godot's D-Bus library then ends your game at once, before `_ExitTree` has finished. A game that saved only there lost its last presses in 3 of 3 tries; the sample, which saves on each press, kept them in every try. So write when something changes.
- **Some ROM calls may wait for a disk** (a USB drive that sleeps takes seconds): `Roms.FromPath`, `rom.Path`, `rom.Read` and `rom.Dispose`. Call them where a wait is fine, such as behind a loading picture. The others return at once, but `ask.Wait`.
- **Who is playing** ([the chapter](players.md)): keep one `RuyaPlayers`, call `Update` once per frame and draw `All`. There is always somebody, one "Player 1" in your editor and on a PC, so you need no other branch. Compare `Person`, never `Slot` alone: another number means that another person may sit there now, who starts at zero while the old score stays as a result; somebody who comes back cannot be recognised. `Update` never waits, and makes no garbage while nothing changes.
- **Poll once per frame,** and never ask for a ROM again by yourself. `Unavailable` (the drive is away): keep the ask, and when the player presses "Try again" call `Roms.Open(ask.Info, out again)`.
- **Threads:** any thread may call `Roms.*` and `Pads.Seat` and use a `Saves`; use one `RomAsk`, one `Rom`, one `RuyaPlayers` or one `Lifecycle` in one thread at a time.
- **Keep the `Rom` in a field while your core runs** (in Unity or Godot, on an object that survives a scene change); dispose it when the core has unloaded. A `Rom` you drop is closed by the garbage collector at any time, and its path dies with it. Dispose it as soon as you can: an open one blocks Eject.
- **Scene changes:** keep `Saves`, `RomAsk` and `Rom` on a persistent object (Unity: `DontDestroyOnLoad`; Godot: an autoload). Call `Roms.Started` or `Roms.StartedOrPick` once per process, and dispose a pending ask in `OnDestroy` or `_ExitTree`.
- **In your editor on Windows** there is no `libruya.so`: every call answers `NotOnRuyaOS` (`Pads.Seat` 0, `RuyaPlayers` one "Player 1", `Lifecycle` no news) and nothing throws. So keep a way for your game to run without a save, or with your own file.
- **On a Linux PC** saves work as on the console, in `$XDG_DATA_HOME/saves`. Set `XDG_DATA_HOME` before your game starts: in .NET, `Environment.SetEnvironmentVariable` does not reach the library. For the ROM door's answers there is the [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console).

What the example does not show (each returns a `RuyaResult` unless said otherwise):

| C call | C# | Limits and notes |
|---|---|---|
| `ruya_saves_open` with options | `Saves.Open(game, out saves, accepts, gameTitle)` | `game` is `[a-z0-9][a-z0-9._-]{0,63}`; `accepts` are the `Compat` ids you can load |
| `ruya_saves_open_rom` | `Saves.OpenRom(rom.Info, out saves)` or `Saves.OpenRom(sha1, system, out saves)` | `Invalid` for a ROM from a path: use `Saves.Open` |
| `ruya_saves_write` | `saves.WriteAsync(info, data)`, or `saves.Write(info, data, out pictureLeftOut)` | a save 256 MiB, a state 1024 MiB (with `Compat`), a picture PNG of 1280 x 720 and 1 MiB; 100 slots of each kind; a slot is `[a-z0-9][a-z0-9._-]{0,31}`, a title 80 characters, progress 120 |
| `ruya_saves_list` | `saves.List(kind, out slots)` | newest first |
| `ruya_saves_remove` | `saves.Remove(kind, slot)` | ask the player first |
| `ruya_roms_started`, `_pick` | `Roms.Started(system, out ask)`, `Roms.Pick(system, out ask)` | one question that can show a card at a time (`Busy`) |
| `ruya_roms_hash` | `Roms.Hash(system, sha1s, out ask)` | 1 to 16 SHA-1s |
| `ruya_roms_list`, `_take_list` | `Roms.List(system, mayAsk, out ask)`, `ask.TakeList(out roms)` | `mayAsk` true only after a press |
| `ruya_roms_from_path` | `Roms.FromPath(path, out ask)` | needs no console |
| `ruya_roms_wait` | `ask.Wait(milliseconds)` | never in the thread that draws |
| `ruya_roms_info` | `rom.Info` | a copy |
| `ruya_roms_member_name`, `_read` | `rom.MemberName(member)` (a string or null), `rom.Read(member, max, out data)` | at most 128 members; `TooBig` above `max` |
| `ruya_roms_fd` | none | use `Path` or `Read` |
| `ruya_players_update` | `players.Update()` (a `bool`), then `players.All` and `players.Source` | 1 to 4 players, by slot, with gaps; true when something changed; `Id` and `Avatar` are planned and empty |
| `ruya_lifecycle_update` | `life.Resumes`, `PausedMs`, `Background`, `MsLeft` | open your pause menu when `Resumes` is another number than the last time; there is no notice before a pause |
| `ruya_input_seat` | `Pads.Seat(path)` (an `int`) | 1 to 4, or 0: not known; once for each controller, when it connects, not every frame ([Controller input](controller-input.md)) |

## Nothing happens

Every call answering `NotOnRuyaOS` is quiet by design. Look at `Library.Problem`: it holds why `libruya.so` did not load or lacks a call (a wrong name, another architecture, an older build), and `Ruya.cs` never logs it by itself. A `libruya.so` of another SDK version with another struct layout is **not** detected: ship the one built from the same SDK as your `Ruya.cs`. Null means the library is there: then there is no console, or your manifest lacks the permission for that call.

**`GD.Print` shows nothing in the journal:** an exported Godot game keeps its lines back. Set `application/run/flush_stdout_on_print` to true in the project settings; Godot's own log is in `user://logs/`.

## From a Linux export to a `.play`

1. Export for **Linux x86_64** (Unity: Build Settings, Linux; Godot: a "Linux" export preset, with a .NET build of the editor and its export templates). For Godot 4.8:
   - Install the .NET 10 SDK. The editor changes the `TargetFramework` of your `.csproj` to `net10.0` when it is lower (it keeps the old file as `.csproj.old`).
   - The project needs a **`.sln` file with the name of the assembly**. The editor makes it with your first C# script, or run `dotnet new sln -n MyGame --format sln` and `dotnet sln MyGame.sln add MyGame.csproj`. Without it `godot --headless --export-release` prints an error, still ends with exit code 0, and the game it wrote crashes at the start. So check that the `data_...` folder is there.
   - The first export needs the network: `dotnet` fetches the .NET runtime that goes into your game from nuget.org.
2. `ruya-pack init mygame --id com.example.mygame --name "My Game"`, then delete `mygame/payload/run.sh` and copy the whole export into `mygame/payload/`, with `libruya.so` where the table says. If `mygame` is inside your Godot project, put an empty file `.gdignore` in it first, or Godot imports its pictures and packs its files into your game.
3. In `play.json`: `run.runner` is `native`, `run.command` starts your program, such as `["${payload}/MyGame.x86_64"]`.
4. Set what your game uses:

| Your game | `play.json` |
|---|---|
| Uses a controller | `permissions.input`: `controllers` |
| Shows who is playing (`RuyaPlayers`) | `permissions.platform`: `["players"]` ([Asking who is playing](play-packages.md#asking-who-is-playing)) |
| Saves with `Ruya.cs` | no permission; `data.saves`: `["data:saves", "data:states"]`, so that the console knows what to back up |
| Is a port that needs the player's ROM | [`requires.rom`](play-packages.md#ports-that-need-the-players-rom); then `${rom}` in `run.command` and `Roms.FromPath`, or `Roms.Hash` |

An emulator that shows the console's picker or a list is a Flatpak with `--system-talk-name=org.ruyaos.Platform1` ([ROMs](roms.md#what-your-app-needs)), not a `.play`.

5. Replace `art/icon.png` (512x512 or larger): `build` refuses the placeholder. An export has other people's code in it, and their licence texts must go with it: put them in `licences/`, at the top of the package. `ruya-pack` does not check this for a `native` game. For Godot with C#:
   - `licences/dotnet/`: `LICENSE.TXT` and `THIRD-PARTY-NOTICES.TXT` from `~/.nuget/packages/microsoft.netcore.app.runtime.linux-x64/<version>/`, where the export got the .NET runtime.
   - `licences/godot/`: `LICENSE.txt` and `COPYRIGHT.txt` (Godot's third-party parts) from the top folder of Godot's source, at the tag of your version, such as `4.8-stable`. The editor and the export templates do not have these files. The engine holds the texts too, for a credits screen: `Engine.GetLicenseText()`, `Engine.GetCopyrightInfo()` and `Engine.GetLicenseInfo()`.
6. `ruya-pack build`, `keygen` and `sign` ([From an empty folder to a signed package](play-packages.md#from-an-empty-folder-to-a-signed-package)), then install it from a USB drive.

[`samples/godot-saves`](../../samples/godot-saves/README.md) is a Godot project that counts presses in a save slot, with its export preset, `play.json` and every command. Its package is 165 MB: most of it is Godot and .NET.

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

## Which seat has a pad, in Godot

Godot 4.8 does not tell a game which device file a pad is: `Input.GetJoyInfo` has the name and the ids, not a path. The sample asks `Pads.Seat` for every `/dev/input/event*` when a pad comes or goes, and leaves out the zeros. That says **which seats have a controller**. With one seat it is that of your one pad. With more, nothing tells you which Godot device has which seat: do not guess it from the order.

## What was proven

On 2026-12-29, with `samples/godot-saves`, Godot 4.8 (.NET) and .NET SDK 10.0.405. The sample took the `SIGTERM` by itself then; it uses `Lifecycle` now, and that version ran off the console only (the last point):

- **The export** compiles in a container without network, after `dotnet restore`.
- **Without `libruya.so`** the exported game reports `NotOnRuyaOS` and runs on. .NET looked only in the `data_...` folder and then where the system looks; a copy beside the program was not found.
- **On the console** (image 0.0.137 in a virtual machine, a signed `.play`), installed and started with `Play1.Install` and `Session1.Launch`, the calls the shell makes, not from its screens: the game starts and draws (Vulkan, in software), a virtual controller presses its button, it saves, lists its slot and reads the count back at the next start, and `Pads.Seat` says player 1.
- **`Session1.Stop` right after a press** (the call Close app makes; the test called it itself, not the shell's button) kept that press in every try (four presses in a row, then the stop, 8 times). In the run that was traced, the write had ended half a second before the signal came. The way out through `SIGTERM` works when only the game gets the signal; with `Session1.Stop` it was cut short, see the bullet on Godot [above](#the-calls).
- **`Lifecycle` in Godot, off the console:** the sample as it is now, exported, without a window (`--headless`), against the [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console), with presses made by a test script. Stopped in the middle of quick presses it had the last one on the disk before it told the console "saved", 10 of 10 times. A `SIGTERM` alone did the same. Stopped before it had loaded, or with a damaged save, it wrote nothing. A save that had failed on a full disk was made at the stop.

## What is unverified

- **Unity, as a whole:** nobody with a licence has tried it. `Ruya.cs` compiles as C# 9 for .NET Standard 2.1; that it works under Unity's Mono and IL2CPP is not tested.
- **Unity's details:** where it looks for `libruya.so`, whether it calls `OnDestroy` on `SIGTERM`, and whether it tells a game which device file a pad is.
- **The console's own screens with a Godot game:** installing it from a USB drive, starting it from Home, and Close app in the Hub.
- **`Lifecycle` in Godot on a console,** and in Unity at all.
- **Godot on real hardware,** with a real controller, with two or more, and `Roms` in a Godot game. Other versions of Godot than 4.8.

## Sources

Checked on 2026-12-29 against: `sdk/csharp/Ruya.cs` and its test `sdk/csharp/tests/test-csharp.sh`, `sdk/ruya-saves.h`, `sdk/ruya-roms.h`, `sdk/ruya-players.h`, `sdk/ruya-lifecycle.h`, [Play packages](play-packages.md). The Godot parts were run as [What was proven](#what-was-proven) says. Nothing here was checked against Unity.
