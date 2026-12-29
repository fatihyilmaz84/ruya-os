# Godot saves (C#)

A Godot project that counts presses of Confirm and keeps the count in a save slot with [`Ruya.cs`](../../sdk/csharp/Ruya.cs), shows its slots and the seats of the controllers, saves the last presses when the console closes it (`Lifecycle`), and what makes a [`.play`](../../docs/developers/engines.md#from-a-linux-export-to-a-play) of its Linux export. CC0.

Run on 2026-12-29 with Godot 4.8 (.NET) and .NET SDK 10.0.405, on RuyaOS 0.0.137 in a virtual machine ([what was proven](../../docs/developers/engines.md#what-was-proven)). That version took the SIGTERM itself. With `Lifecycle` in its place the sample was exported and run without a window (`--headless`) against the developer mock, not yet on a console: stopped in the middle of quick presses it had the last one on the disk before it said so (10 of 10), and a save that had failed was made at the stop. What a SIGTERM alone does to it on a console is not verified: on 0.0.137 Close app also ended Godot's D-Bus connection, and with it the game (RUY-2491: fixed in the code, the check on a booted console is pending). If your editor is another version, change `Godot.NET.Sdk/4.8.0` in `GodotSaves.csproj` to its version.

## The steps (on Linux, in this folder)

You need a Godot editor with .NET and its export templates, the .NET 10 SDK, a C compiler, `make` and `ruya-pack`. The first export fetches packages from nuget.org.

```sh
make -C ../../sdk
mkdir -p package/payload package/art
cp ../hello-play-native/package/art/icon.png ../hello-play-native/package/art/hero.png package/art/
godot --headless --export-release Linux package/payload/GodotSaves.x86_64
cp -L ../../sdk/build/libruya.so package/payload/data_GodotSaves_linuxbsd_x86_64/
ruya-pack build package -o godot-saves.play.zip
ruya-pack keygen mine
ruya-pack sign godot-saves.play.zip --key mine.key
```

If the `cp` of `libruya.so` finds no folder, the export failed: Godot ends with exit code 0 all the same, so read what it printed. `package/.gdignore` keeps Godot out of the package's own folder.

A package you give to others also needs the licence texts of what is in it. .NET's come with the export:

```sh
mkdir -p package/licences/dotnet package/licences/godot
# 10.0.16: the .NET version your export used
cp ~/.nuget/packages/microsoft.netcore.app.runtime.linux-x64/10.0.16/*.TXT package/licences/dotnet/
```

Godot's are `LICENSE.txt` and `COPYRIGHT.txt` from its source, for `package/licences/godot/` ([step 5](../../docs/developers/engines.md#from-a-linux-export-to-a-play)). Then `build` and `sign` again.

## The check on a console

There is no script for it: it would need the Godot editor. By hand (the first install needs the network when the console lacks the Flatpak runtime). In the virtual machine the package was installed, started and closed over D-Bus (`Play1.Install`, `Session1.Launch` and `Session1.Stop`, the call Close app makes), not from the console's screens, and the controller was a virtual one:

1. On a PC, `./package/payload/GodotSaves.x86_64 --headless` with `libruya.so` taken away says `Not saving: NotOnRuyaOS` and runs on. Put the file back.
2. Install `godot-saves.play.zip` from a USB drive and start it with a controller: it says `Controllers: player 1`.
3. Press Confirm three times: `Presses: 3`, and the slot's line says `3 presses`.
4. Press several times quickly and choose Close app right away. Start it again: it has the count you closed it with. The package asks for `permissions.platform: ["lifecycle"]`, so it is told before it is ended; with the lifecycle events turned off in Settings only the SIGTERM comes, which should do the same (not verified, see above).

`journalctl -b | grep Presses` shows the same lines as the screen.
