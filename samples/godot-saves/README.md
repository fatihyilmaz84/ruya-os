# Godot saves (C#)

A Godot project that counts presses of Confirm and keeps the count in a save slot with [`Ruya.cs`](../../sdk/csharp/Ruya.cs), and what makes a [`.play`](../../docs/developers/engines.md#from-a-linux-export-to-a-play) of its Linux export. CC0.

**Not run:** this project has not been compiled, exported or started. It was written against Godot 4.4 with .NET; if your editor is another version, change `Godot.NET.Sdk/4.4.1` in `GodotSaves.csproj` to its version.

## The steps (on Linux, in this folder)

You need a Godot editor with .NET and its export templates, the .NET SDK, a C compiler, `make` and `ruya-pack`.

```sh
make -C ../../sdk
mkdir -p export package/art
cp ../hello-play-native/package/art/icon.png ../hello-play-native/package/art/hero.png package/art/
godot --headless --export-release Linux export/GodotSaves.x86_64
mkdir -p package/payload
cp -r export/. package/payload/
cp -L ../../sdk/build/libruya.so "package/payload/data_GodotSaves_linuxbsd_x86_64/libruya.so"
ruya-pack build package -o godot-saves.play.zip
ruya-pack keygen mine
ruya-pack sign godot-saves.play.zip --key mine.key
```

Install `godot-saves.play.zip` from a USB drive, start it, press Confirm a few times, close it and start it again: the count is still there.
