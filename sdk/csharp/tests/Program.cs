// SPDX-License-Identifier: CC0-1.0
// The test of Ruya.cs, a plain program; tests/test-csharp.sh says how each part is started.
//   layout <file>   the structs, constants and error numbers against what the C compiler says (check.py)
//   absent          no usable libruya.so: every way in answers NotOnRuyaOS
//   old, old-rom    a libruya.so that lacks the calls after the first (tests/stub.c): every other call
//   saves           against the real library; XDG_DATA_HOME is an empty folder
//   nodata          XDG_DATA_HOME is a folder that is not there
//   term, term-check  a SIGTERM during queued writes, taken as a game takes Close app; then the save is there
//   sigterm-alone   without the library CatchSigterm changes nothing: a SIGTERM ends the program
//   stop            a SIGTERM during queued writes, taken with Lifecycle, without a Dispose; then term-check
//   roms <mock>     against the developer mock on a private bus
//   players <mock>  the same: people who come, go and swap
//   life <mock>     the same: behind Home, back, and Stopping while a write is under way
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Ruya;
using Path = System.IO.Path;

static class Program
{
    static int Main(string[] args)
    {
        switch (args[0])
        {
            case "layout": Layout(args[1]); break;
            case "absent": Absent(); break;
            case "old": Old(); break;
            case "old-rom": OldRom(); break;
            case "saves": SavesTest(); break;
            case "term": Term(); break;
            case "term-check": TermCheck(); break;
            case "sigterm-alone": SigtermAlone(); break;
            case "stop": Stop(); break;
            case "nodata": NoData(); break;
            case "roms": RomsTest(args[1]); break;
            case "players": PlayersTest(args[1]); break;
            case "life": LifeTest(args[1]); break;
            default: throw new ArgumentException(args[0]);
        }
        Console.WriteLine($"ruya-csharp {args[0]}: ok");
        return 0;
    }

    static void Check(bool ok, [CallerLineNumber] int line = 0, [CallerArgumentExpression("ok")] string what = null)
    {
        if (!ok)
            throw new Exception($"line {line}: {what}");
    }

    static void Is<T>(T got, T want, [CallerLineNumber] int line = 0, [CallerArgumentExpression("got")] string what = null)
    {
        if (!EqualityComparer<T>.Default.Equals(got, want))
            throw new Exception($"line {line}: {what} is {got}, not {want}");
    }

    static void Throws<T>(Action call, [CallerLineNumber] int line = 0) where T : Exception
    {
        try
        {
            call();
        }
        catch (T)
        {
            return;
        }
        throw new Exception($"line {line}: no {typeof(T).Name}");
    }

    // ---- Layout.

    static void Layout(string file)
    {
        var structs = new[]
        {
            typeof(Native.ruya_saves_options), typeof(Native.ruya_save_info), typeof(Native.ruya_save_item),
            typeof(Native.ruya_rom_info), typeof(Native.ruya_player), typeof(Native.ruya_players),
            typeof(Native.ruya_lifecycle),
        }.ToDictionary(t => t.Name);
        var fields = structs.Keys.ToDictionary(n => n, n => 0);
        var errors = new Dictionary<string, RuyaResult>
        {
            ["EPERM"] = RuyaResult.NotAnApp, ["ENOENT"] = RuyaResult.NotFound, ["EIO"] = RuyaResult.Io,
            ["ENOMEM"] = RuyaResult.NoMemory, ["EACCES"] = RuyaResult.NotAllowed, ["EBUSY"] = RuyaResult.Busy,
            ["ENODEV"] = RuyaResult.Unavailable, ["EISDIR"] = RuyaResult.IsFolder, ["EINVAL"] = RuyaResult.Invalid,
            ["EMFILE"] = RuyaResult.TooManyFiles, ["EFBIG"] = RuyaResult.TooBig, ["ENOSPC"] = RuyaResult.NoSpace,
            ["ENOSYS"] = RuyaResult.NotOnRuyaOS, ["EBADMSG"] = RuyaResult.Damaged,
            ["ENOTSUP"] = RuyaResult.Unsupported, ["ECANCELED"] = RuyaResult.Canceled,
        };
        var constants = new Dictionary<string, long>
        {
            ["RUYA_SAVE_MAX_BYTES"] = Saves.MaxSaveBytes, ["RUYA_STATE_MAX_BYTES"] = Saves.MaxStateBytes,
            ["RUYA_PICTURE_MAX_BYTES"] = Saves.MaxPictureBytes, ["RUYA_SAVES_MAX_SLOTS"] = Saves.MaxSlots,
            ["RUYA_ROMS_MAX_SHA1S"] = Roms.MaxSha1s, ["RUYA_ROMS_MAX_MEMBERS"] = Roms.MaxMembers,
            ["RUYA_SAVE"] = (long)SaveKind.Save, ["RUYA_STATE"] = (long)SaveKind.State,
            ["RUYA_PLAYERS_MAX"] = RuyaPlayers.Max, ["RUYA_PLAYERS_NOT_YET"] = (long)PlayersSource.NotYet,
            ["RUYA_PLAYERS_CONSOLE"] = (long)PlayersSource.Console,
            ["RUYA_PLAYERS_NO_CONSOLE"] = (long)PlayersSource.NoConsole,
        };
        var seenStructs = new HashSet<string>();
        int seenErrors = 0, seenConstants = 0;
        foreach (var line in File.ReadAllLines(file))
        {
            var word = line.Split(' ');
            switch (word[0])
            {
                case "struct":
                    Check(structs.ContainsKey(word[1]));
                    Is($"{word[1]} {Marshal.SizeOf(structs[word[1]])}", $"{word[1]} {word[2]}");
                    seenStructs.Add(word[1]);
                    break;
                case "field":
                    Check(structs[word[1]].GetField(word[2]) != null, what: line);
                    Is($"{word[1]}.{word[2]} {Marshal.OffsetOf(structs[word[1]], word[2])}",
                       $"{word[1]}.{word[2]} {word[3]}");
                    Is($"{word[2]} {Size(structs[word[1]].GetField(word[2]))}", $"{word[2]} {word[4]}");
                    fields[word[1]]++;
                    break;
                case "errno":
                    Is($"{word[1]} {-(int)errors[word[1]]}", $"{word[1]} {word[2]}");
                    seenErrors++;
                    break;
                case "const":
                    Is($"{word[1]} {constants[word[1]]}", $"{word[1]} {word[2]}");
                    seenConstants++;
                    break;
                case "again":
                    Is(Native.Again, -int.Parse(word[1]));
                    break;
                default:
                    throw new Exception(line);
            }
        }
        Is(seenStructs.Count, structs.Count);
        foreach (var s in structs)
            Is($"{s.Key} {fields[s.Key]}", $"{s.Key} {s.Value.GetFields().Length}");
        Is(seenErrors, errors.Count);
        Is(seenConstants, constants.Count);
        // Every named error was compared.
        Is(errors.Values.Distinct().Count(), Enum.GetValues(typeof(RuyaResult)).Cast<int>().Count(v => v < 0));
    }

    static int Size(FieldInfo field)
    {
        var array = field.GetCustomAttribute<MarshalAsAttribute>(); // of bytes
        return array == null ? Marshal.SizeOf(field.FieldType) : array.SizeConst;
    }

    // ---- Without the library.

    static void Absent()
    {
        Is(Saves.Open(null, out var saves), RuyaResult.NotOnRuyaOS);
        Check(saves == null);
        Is(Saves.OpenRom(new string('a', 40), "nes", out saves), RuyaResult.NotOnRuyaOS);
        Check(saves == null);
        var asks = new (string, Func<(RuyaResult, RomAsk)>)[]
        {
            ("started", () => (Roms.Started(null, out var a), a)),
            ("started or pick", () => (Roms.StartedOrPick("nes", out var a), a)),
            ("pick", () => (Roms.Pick("nes", out var a), a)),
            ("hash", () => (Roms.Hash("nes", new[] { new string('a', 40) }, out var a), a)),
            ("list", () => (Roms.List(null, false, out var a), a)),
            ("open", () => (Roms.Open(new RomInfo { Id = new string('a', 32) }, out var a), a)),
            ("from path", () => (Roms.FromPath("game.nes", out var a), a)),
        };
        foreach (var (name, ask) in asks)
        {
            var (result, asked) = ask();
            Check(result == RuyaResult.NotOnRuyaOS && asked == null, what: name);
        }
        Is(Pads.Seat("/dev/input/event7"), 0);
        Alone();
        NothingHappens();
        Check(Library.Problem != null);
        // The guide's example (tests/Example.cs), as in the editor on Windows: nothing throws.
        var example = new Example();
        example.Start();
        Check(example.Load() == null);
        Is(example.Save(new byte[1]).Result, RuyaResult.NotOnRuyaOS);
        example.AskForRom();
        example.Update();
        example.TryAgain();
        example.UpdatePlayers();
        Check(!example.MustQuit(new byte[1]));
        example.Close();
        // A mistake of the program is one everywhere.
        Throws<ArgumentNullException>(() => Roms.FromPath(null, out _));
    }

    // tests/stub.c: a libruya.so that has the calls that open something and none of the others.
    static void Old()
    {
        Is(Saves.Open(null, out var saves), RuyaResult.Ok);
        Is(saves.Write(new SaveInfo { Slot = "a" }, new byte[1]), RuyaResult.NotOnRuyaOS);
        Is(saves.WriteAsync(new SaveInfo { Slot = "a" }, new byte[1]).Result, RuyaResult.NotOnRuyaOS);
        Is(saves.Read(SaveKind.Save, "a", out var data), RuyaResult.NotOnRuyaOS);
        Is(saves.List(SaveKind.Save, out var slots), RuyaResult.NotOnRuyaOS);
        Is(saves.Remove(SaveKind.Save, "a"), RuyaResult.NotOnRuyaOS);
        Check(data == null && slots == null);
        saves.Dispose();
        saves.Dispose();

        Is(Roms.FromPath("game", out var ask), RuyaResult.Ok);
        Is(ask.Poll(), RuyaResult.NotOnRuyaOS);
        Is(ask.Wait(0), RuyaResult.NotOnRuyaOS);
        Is(ask.Take(out var rom), RuyaResult.NotOnRuyaOS);
        Is(ask.TakeList(out var list), RuyaResult.NotOnRuyaOS);
        Check(rom == null && list == null && ask.Info == null);
        ask.Dispose();
        ask.Dispose();

        Is(Pads.Seat("/dev/input/event7"), 0);
        Alone();
        NothingHappens();

        // An error without a name keeps its number.
        var unnamed = Roms.Pick("nes", out ask);
        Is((int)unnamed, -99);
        Check(unnamed != RuyaResult.Ok && unnamed.ToString() == "-99" && ask == null);
    }

    static void OldRom()
    {
        // The stub seats one path, so this shows that the path arrives and the seat comes back.
        Is(Pads.Seat("/dev/input/event7"), 3);
        Is(Pads.Seat(null), 0);
        Is(Roms.FromPath("game", out var ask), RuyaResult.Ok);
        Is(ask.Take(out var rom), RuyaResult.Ok);
        Is(rom.Path(out var path), RuyaResult.NotOnRuyaOS);
        Is(rom.Read(0, 1, out var data), RuyaResult.NotOnRuyaOS);
        Check(path == null && data == null && rom.MemberName(0) == null);
        rom.Dispose();
        rom.Dispose();
        ask.Dispose();
    }

    // ---- Saves.

#pragma warning disable 0649 // glibc fills it
    [StructLayout(LayoutKind.Sequential)]
    struct Mallinfo
    {
        public UIntPtr arena, ordblks, smblks, hblks, hblkhd, usmblks, fsmblks, uordblks, fordblks, keepcost;
    }
#pragma warning restore 0649

    [DllImport("libc.so.6")]
    static extern Mallinfo mallinfo2();

    static ulong InUse()
    {
        var m = mallinfo2();
        return m.uordblks.ToUInt64() + m.hblkhd.ToUInt64();
    }

    static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    static byte[] Png()
    {
        var png = new byte[33];
        new byte[] { 0x89, (byte)'P', (byte)'N', (byte)'G', 13, 10, 26, 10, 0, 0, 0, 13, (byte)'I', (byte)'H',
                     (byte)'D', (byte)'R', 0, 0, 2, 128, 0, 0, 1, 104 }.CopyTo(png, 0); // 640 x 360
        return png;
    }

    static string NewestData(string slot)
    {
        return Directory.GetFiles(slot, "data-*").OrderBy(f => ulong.Parse(f.Substring(f.LastIndexOf('-') + 1))).Last();
    }

    static void SavesTest()
    {
        var data = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
        const string title = "Øresund – 港 \U0001F3AE";

        Is(Saves.Open(null, out var saves, gameTitle: title), RuyaResult.Ok);
        Is(saves.Read(SaveKind.Save, "slot1", out var got), RuyaResult.NotFound);
        Check(got == null);
        Is(saves.List(SaveKind.Save, out var slots), RuyaResult.Ok);
        Is(slots.Length, 0);

        var info = new SaveInfo
        {
            Slot = "slot1", Title = title, Progress = "Chapter 3", PlaySeconds = 4210, Autosave = true,
            FormatId = "sram", Picture = Png(),
        };
        Is(saves.Write(info, Bytes("first"), out var leftOut), RuyaResult.Ok);
        Check(!leftOut);
        Is(saves.Read(SaveKind.Save, "slot1", out got, out var previous), RuyaResult.Ok);
        Check(!previous && got.SequenceEqual(Bytes("first")));

        Is(saves.List(SaveKind.Save, out slots), RuyaResult.Ok);
        var slot = slots.Single();
        Is(slot.Slot, "slot1");
        Is(slot.Title, title);
        Is(slot.Progress, "Chapter 3");
        Is(slot.PlaySeconds, 4210UL);
        Is(slot.FormatId, "sram");
        Is(slot.Compat, null);
        Is(slot.Size, 5UL);
        Check(slot.Kind == SaveKind.Save && slot.Autosave && slot.Fits && !slot.Damaged);
        Check(slot.SavedAt + 60 > (ulong)DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        Check(File.ReadAllBytes(slot.PicturePath).SequenceEqual(Png()));

        info.Picture = Bytes("no PNG");
        Is(saves.Write(info, Bytes("second"), out leftOut), RuyaResult.Ok);
        Check(leftOut);

        // Damaged: the newest bytes first, then the description.
        var folder = Path.Combine(data, "saves", "main", "slot1");
        File.WriteAllText(NewestData(folder), "broken");
        Is(saves.Read(SaveKind.Save, "slot1", out got, out previous), RuyaResult.Ok);
        Check(previous && got.SequenceEqual(Bytes("first")));
        File.WriteAllText(Path.Combine(folder, "slot.json"), "{");
        Is(saves.Read(SaveKind.Save, "slot1", out got), RuyaResult.Damaged);
        Is(saves.List(SaveKind.Save, out slots), RuyaResult.Ok);
        Check(slots.Single().Damaged && !slots[0].Fits && slots[0].Slot == "slot1" && slots[0].Title == null);

        Is(saves.Remove(SaveKind.Save, "slot1"), RuyaResult.Ok);
        Is(saves.Read(SaveKind.Save, "slot1", out got), RuyaResult.NotFound);
        Is(saves.Remove(SaveKind.Save, "slot1"), RuyaResult.NotFound);
        Is(saves.Write(new SaveInfo { Slot = "Not A Slot" }, got = new byte[0]), RuyaResult.Invalid);
        Is(saves.Write(new SaveInfo { Slot = "empty" }, got), RuyaResult.Ok);
        Is(saves.Read(SaveKind.Save, "empty", out got), RuyaResult.Ok);
        Is(got.Length, 0);

        // A state has a compat id, and only a build that accepts it loads it.
        var state = new SaveInfo { Kind = SaveKind.State, Slot = "quick" };
        Is(saves.Write(state, Bytes("memory")), RuyaResult.Invalid);
        state.Compat = "core-4.1";
        Is(saves.Write(state, Bytes("memory")), RuyaResult.Ok);
        Is(saves.Read(SaveKind.State, "quick", out got), RuyaResult.Unsupported);
        Is(saves.List(SaveKind.State, out slots), RuyaResult.Ok);
        Check(!slots.Single().Fits && !slots[0].Damaged && slots[0].Compat == "core-4.1");
        Is(Saves.Open(null, out var newer, new[] { "core-4.0", "core-4.1" }), RuyaResult.Ok);
        Is(newer.Read(SaveKind.State, "quick", out got), RuyaResult.Ok);
        Check(got.SequenceEqual(Bytes("memory")));
        newer.Dispose();

        var sha1 = "0123456789012345678901234567890123456789";
        Is(Saves.OpenRom(sha1, "snes", out var rom, "A Game"), RuyaResult.Ok);
        Is(rom.Write(new SaveInfo { Slot = "a" }, Bytes("x")), RuyaResult.Ok);
        Check(Directory.Exists(Path.Combine(data, "saves", "rom-" + sha1, "a")));
        rom.Dispose();
        Is(Saves.OpenRom("short", "snes", out rom), RuyaResult.Invalid);
        Check(rom == null);

        // The library's buffer is given back: 8 reads of 48 MiB leave less than one of them in use.
        var big = new byte[48 << 20];
        Is(saves.Write(new SaveInfo { Slot = "big" }, big), RuyaResult.Ok);
        ulong before = InUse();
        for (int i = 0; i < 8; i++)
        {
            Is(saves.Read(SaveKind.Save, "big", out got), RuyaResult.Ok);
            Is(got.Length, big.Length);
        }
        Check(InUse() < before + (ulong)big.Length);

        Throws<ArgumentNullException>(() => saves.Write(null, big));
        Throws<ArgumentNullException>(() => saves.Write(new SaveInfo { Slot = "a" }, null));
        Throws<ArgumentNullException>(() => saves.Read(SaveKind.Save, null, out _));
        Throws<ArgumentNullException>(() => saves.Remove(SaveKind.Save, null));
        Throws<ArgumentNullException>(() => Saves.OpenRom(null, "snes", out _));
        Throws<ArgumentNullException>(() => Saves.Open(null, out _, new string[] { null }));
        Throws<ArgumentException>(() => saves.Read(SaveKind.Save, "a\0b", out _));
        saves.Dispose();
        saves.Dispose();
        Throws<ObjectDisposedException>(() => saves.Read(SaveKind.Save, "big", out _));

        // Read, List, Remove and Write come after the writes under way; WriteAsync keeps a copy.
        var buffer = Bytes("kept");
        var asked = new SaveInfo { Slot = "copy" };
        using (var queue = OpenSaves(null))
        {
            var slow = queue.WriteAsync(new SaveInfo { Slot = "big" }, big);
            var written = queue.WriteAsync(asked, buffer);
            buffer[0] = (byte)'x';
            asked.Slot = "other";
            Is(queue.Read(SaveKind.Save, "copy", out got), RuyaResult.Ok);
            Check(got.SequenceEqual(Bytes("kept")));
            Check(slow.IsCompleted && written.IsCompleted);
            queue.WriteAsync(new SaveInfo { Slot = "big" }, big);
            queue.WriteAsync(new SaveInfo { Slot = "listed" }, buffer);
            Is(queue.List(SaveKind.Save, out var listed), RuyaResult.Ok);
            Check(listed.Any(s => s.Slot == "listed"));
            queue.WriteAsync(new SaveInfo { Slot = "big" }, big);
            queue.WriteAsync(new SaveInfo { Slot = "gone" }, buffer);
            Is(queue.Remove(SaveKind.Save, "gone"), RuyaResult.Ok);
            // A remove of another thread is queued too: beside a write it would make that one Busy.
            var removing = true;
            var remover = new Thread(() =>
            {
                while (Volatile.Read(ref removing))
                {
                    var removed = queue.Remove(SaveKind.Save, "raced");
                    Check(removed == RuyaResult.Ok || removed == RuyaResult.NotFound);
                }
            });
            remover.Start();
            var raced = Enumerable.Range(0, 300).Select(_ => queue.WriteAsync(new SaveInfo { Slot = "raced" }, buffer))
                                  .ToArray();
            foreach (var one in raced)
                Is(one.Result, RuyaResult.Ok);
            Volatile.Write(ref removing, false);
            remover.Join();
            var older = queue.WriteAsync(new SaveInfo { Slot = "big" }, big);
            Is(queue.Write(new SaveInfo { Slot = "big" }, buffer), RuyaResult.Ok);
            Is(older.Result, RuyaResult.Ok);
            Is(queue.Read(SaveKind.Save, "big", out got), RuyaResult.Ok);
            Check(got.SequenceEqual(buffer));
        }

        // A Saves is freed, disposed or dropped. Each keeps a copy of its compat ids, about 128 KiB here.
        var ids = Enumerable.Range(0, 2000).Select(i => "core-" + i + new string('x', 40)).ToArray();
        foreach (var dispose in new[] { true, false })
        {
            before = InUse();
            OpenMany(ids, dispose);
            Collect();
            Check(InUse() < before + (8UL << 20), what: dispose ? "disposed Saves stay" : "dropped Saves stay");
        }

        FromPath(data);
        ExampleSaves(data);
        AloneWithTheLibrary();
        Is(Pads.Seat("/dev/null"), 0);
        Is(Pads.Seat(null), 0);
        Is(Library.Problem, null);
    }

    static Saves OpenSaves(string[] accepts)
    {
        Is(Saves.Open(null, out var opened, accepts), RuyaResult.Ok);
        return opened;
    }

    // The guide's example keeps the last save when the game closes, and writes over nothing it could not load.
    static void ExampleSaves(string data)
    {
        var slow = new byte[16 << 20];
        for (int i = 0; i < 5; i++)
        {
            var saving = new Example();
            saving.Load();
            var first = saving.Save(slow);
            var second = saving.Save(Bytes("last " + i));
            if (i == 4) // a second Load of a running game reads what it just saved
                Check(saving.Load().SequenceEqual(Bytes("last " + i)));
            saving.Close();
            Check(first.IsCompleted && second.IsCompleted);
            Is(first.Result, RuyaResult.Ok);
            Is(second.Result, RuyaResult.Ok);
            var again = new Example();
            Check(again.Load().SequenceEqual(Bytes("last " + i)));
            again.Close();
        }
        Directory.Delete(Path.Combine(data, "saves", "main", "slot1"), true);
        var folder = Path.Combine(data, "saves", "main", "slot1");
        var example = new Example();
        Is(example.Save(new byte[1]).Result, RuyaResult.Invalid); // before Load
        Check(example.Load() == null);
        Is(example.Save(Bytes("new")).Result, RuyaResult.Ok);
        Check(example.Load().SequenceEqual(Bytes("new")));
        example.Close();

        File.WriteAllText(Path.Combine(folder, "slot.json"), "{");
        example = new Example();
        Check(example.Load() == null);
        Is(example.Save(Bytes("over it")).Result, RuyaResult.Damaged);
        Is(File.ReadAllText(Path.Combine(folder, "slot.json")), "{");
        example.Close();
    }

    [DllImport("libc.so.6")]
    static extern int kill(int pid, int signal);

    // Without the registration the signal ends the process here, and the last write with it.
    static void Term()
    {
        var saves = OpenSaves(null);
        using var stopped = new ManualResetEventSlim();
        using var registration = PosixSignalRegistration.Create(PosixSignal.SIGTERM, signal =>
        {
            signal.Cancel = true;
            stopped.Set();
        });
        for (int i = 0; i < 4; i++)
            saves.WriteAsync(new SaveInfo { Slot = "closing" }, new byte[16 << 20]);
        saves.WriteAsync(new SaveInfo { Slot = "closing" }, Bytes("last"));
        Is(kill(Environment.ProcessId, 15), 0);
        Check(stopped.Wait(10000));
        saves.Dispose();
    }

    static void TermCheck()
    {
        using var saves = OpenSaves(null);
        Is(saves.Read(SaveKind.Save, "closing", out var data), RuyaResult.Ok);
        Check(data.SequenceEqual(Bytes("last")));
    }

    // The same way out with Lifecycle: Saved waits for the writes, so nothing is disposed here.
    static void Stop()
    {
        Is(Lifecycle.CatchSigterm(), RuyaResult.Ok);
        Is(Lifecycle.CatchSigterm(), RuyaResult.Ok);
        Collect(); // the registration stays
        var life = new Lifecycle();
        Check(!life.Update() && !life.Stopping);
        var saves = OpenSaves(null);
        for (int i = 0; i < 4; i++)
            saves.WriteAsync(new SaveInfo { Slot = "closing" }, new byte[16 << 20]);
        Is(kill(Environment.ProcessId, 15), 0);
        Until(life, () => life.Stopping);
        Check(life.MsLeft > 0 && life.MsLeft <= 5000);
        var last = saves.WriteAsync(new SaveInfo { Slot = "closing" }, Bytes("last"));
        life.Saved(saves).Wait();
        Check(last.IsCompleted);
        Is(last.Result, RuyaResult.Ok);
        Check(!life.Update() && life.Stopping); // one stop
    }

    static void SigtermAlone()
    {
        Is(Lifecycle.CatchSigterm(), RuyaResult.NotOnRuyaOS);
        Is(kill(Environment.ProcessId, 15), 0);
        Thread.Sleep(10000);
    }

    static void NoData()
    {
        var example = new Example();
        Check(example.Load() == null);
        Is(example.Save(new byte[1]).Result, RuyaResult.NotFound);
        example.Close();
        Check(!Directory.Exists(Environment.GetEnvironmentVariable("XDG_DATA_HOME")));
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    static void OpenMany(string[] accepts, bool dispose)
    {
        for (int i = 0; i < 128; i++)
        {
            var saves = OpenSaves(accepts);
            if (dispose)
                saves.Dispose();
        }
    }

    static void Collect()
    {
        GC.Collect();
        GC.WaitForPendingFinalizers();
        GC.Collect();
    }

    // A ROM from a path needs no console.
    static void FromPath(string folder)
    {
        var file = Path.Combine(folder, "Spiel – 1.nes");
        File.WriteAllText(file, "a cartridge");
        Is(Roms.FromPath(file, out var ask), RuyaResult.Ok);
        Is(ask.Poll(), RuyaResult.Ok);
        Is(ask.Take(out var rom), RuyaResult.Ok);
        Is(ask.Take(out var again), RuyaResult.Invalid);
        Check(again == null && ask.Info == null);
        ask.Dispose(); // the ROM outlives it
        Throws<ObjectDisposedException>(() => ask.Poll());
        Is(rom.Info.Members, 1u);
        Is(Saves.OpenRom(rom.Info, out var none), RuyaResult.Invalid);
        Check(none == null);
        Throws<ArgumentNullException>(() => Saves.OpenRom((RomInfo)null, out _));
        Check(rom.Info.Available && rom.Info.Id == null && rom.Info.Sha1 == null);
        Is(rom.Path(out var path), RuyaResult.Ok);
        Is(path, file);
        Is(rom.MemberName(0), "Spiel – 1.nes");
        Is(rom.MemberName(1), null);
        Is(rom.Read(0, 4, out var got), RuyaResult.TooBig);
        Check(got == null);
        Is(rom.Read(0, 1 << 20, out got), RuyaResult.Ok);
        Check(got.SequenceEqual(Bytes("a cartridge")));
        Is(rom.Read(1, 1 << 20, out got), RuyaResult.Invalid);
        Throws<ArgumentOutOfRangeException>(() => rom.Read(0, -1, out _));
        rom.Dispose();
        rom.Dispose();
        Throws<ObjectDisposedException>(() => rom.Path(out _));

        Is(Roms.FromPath(folder, out ask), RuyaResult.Ok);
        Is(ask.Poll(), RuyaResult.IsFolder);
        ask.Dispose();
        Is(Roms.FromPath(Path.Combine(folder, "none"), out ask), RuyaResult.Ok);
        Is(ask.Poll(), RuyaResult.NotFound);
        ask.Dispose();
        Is(Roms.Pick("Not A System", out ask), RuyaResult.Invalid);
        Check(ask == null);
        Throws<ArgumentNullException>(() => Roms.Open(null, out _));
        Throws<ArgumentNullException>(() => Roms.Hash("nes", null, out _));
        Throws<ArgumentNullException>(() => Roms.Pick(null, out _));
        Throws<ArgumentNullException>(() => Roms.StartedOrPick(null, out _));
    }

    // ---- Players.

    // The one who is there when no console says who plays.
    static void IsPlayerOne(RuyaPlayers players, PlayersSource source, [CallerLineNumber] int line = 0)
    {
        Is(players.Source, source, line);
        Is(Say(players), "1 #3a5bd9", line);
        var one = players.All[0];
        Check(one.Person == 1 && one.Name == "Player 1" && !one.Shared && one.Id == "" && one.Avatar == "", line);
    }

    // Without a library that can say it: one exception, not one in every frame.
    static void Alone()
    {
        var players = new RuyaPlayers();
        IsPlayerOne(players, PlayersSource.NotYet);
        int thrown = 0;
        EventHandler<System.Runtime.ExceptionServices.FirstChanceExceptionEventArgs> count = (_, _) => thrown++;
        AppDomain.CurrentDomain.FirstChanceException += count;
        Check(players.Update());
        for (int i = 0; i < 100; i++)
            Check(!players.Update());
        AppDomain.CurrentDomain.FirstChanceException -= count;
        Is(thrown, 1);
        IsPlayerOne(players, PlayersSource.NoConsole);
    }

    // The library says the same as Ruya.cs does without it.
    static void AloneWithTheLibrary()
    {
        var players = new RuyaPlayers();
        IsPlayerOne(players, PlayersSource.NotYet);
        Check(players.Update());
        IsPlayerOne(players, players.Source);
        Until(players, () => players.Source == PlayersSource.NoConsole);
        IsPlayerOne(players, PlayersSource.NoConsole);
    }

    static string Say(RuyaPlayers players)
    {
        return string.Join(" ", players.All.Select(p => $"{p.Slot} #{p.Color:x6}{(p.Away ? " (away)" : "")}"));
    }

    static void Until(RuyaPlayers players, Func<bool> done, [CallerLineNumber] int line = 0)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Check(clock.Elapsed.TotalSeconds < 60, line, $"{Say(players)}, {players.Source}");
            players.Update();
            Thread.Sleep(16);
        }
    }

    static void PlayersTest(string mock)
    {
        mockProgram = mock;
        var players = new RuyaPlayers();
        Until(players, () => Say(players) == "1 #3a5bd9 2 #2e7d3a");
        Is(players.Source, PlayersSource.Console);
        var start = players.All;
        Is(start[1].Name, "Player 2");
        Check(start[0].Person != start[1].Person && start[1].Person != 0);
        Check(!start[1].Shared && start[1].Id == "" && start[1].Avatar == "");

        // The guide's example gives a seat's next person a fresh start.
        var example = new Example();
        example.UpdatePlayers();
        example.Scores[0] = example.Scores[1] = 7;

        Run(mock, "away", "2", "on");
        Until(players, () => Say(players) == "1 #3a5bd9 2 #2e7d3a (away)");
        Is(players.All[1].Person, start[1].Person);
        Check(!start[1].Away); // what a game kept stays as it was
        Run(mock, "away", "2", "off");
        Until(players, () => Say(players) == "1 #3a5bd9 2 #2e7d3a");
        example.UpdatePlayers();
        Check(example.Scores[0] == 7 && example.Scores[1] == 7);

        // Another person in seat 2, with the same colour.
        Run(mock, "join", "2", "p3");
        Until(players, () => players.All.Length == 2 && players.All[1].Person != start[1].Person);
        Is(Say(players), "1 #3a5bd9 2 #2e7d3a");
        Is(players.All[0].Person, start[0].Person);
        example.UpdatePlayers();
        Check(example.Scores[0] == 7 && example.Scores[1] == 0);
        Check(example.Results.SequenceEqual(new[] { (2, 7) }));

        // A gap in the seats, then nobody but seat 1.
        Run(mock, "join", "4", "p2");
        Run(mock, "leave", "2");
        Until(players, () => Say(players) == "1 #3a5bd9 4 #2e7d3a");
        Run(mock, "leave", "4");
        Until(players, () => Say(players) == "1 #3a5bd9");

        // A frame in which nothing changes makes no garbage.
        while (players.Update())
        {
        }
        long before = GC.GetAllocatedBytesForCurrentThread();
        bool changed = false;
        for (int i = 0; i < 1000; i++)
            changed |= players.Update();
        long made = GC.GetAllocatedBytesForCurrentThread() - before;
        Check(!changed);
        Is(made, 0L);
        Is(Library.Problem, null);
    }

    // ---- The lifecycle.

    // Without a library that can say it: one exception, not one in every frame.
    static void NothingHappens()
    {
        var life = new Lifecycle();
        int thrown = 0;
        EventHandler<System.Runtime.ExceptionServices.FirstChanceExceptionEventArgs> count = (_, _) => thrown++;
        AppDomain.CurrentDomain.FirstChanceException += count;
        for (int i = 0; i < 100; i++)
            Check(!life.Update());
        AppDomain.CurrentDomain.FirstChanceException -= count;
        Is(thrown, 1);
        Check(!life.Stopping && !life.Background && life.Resumes == 0 && life.MsLeft == 0 && life.PausedMs == 0);
        Check(life.Saved(null).IsCompleted);
        Is(Lifecycle.CatchSigterm(), RuyaResult.NotOnRuyaOS);
    }

    static void Until(Lifecycle life, Func<bool> done, [CallerLineNumber] int line = 0)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Check(clock.Elapsed.TotalSeconds < 60, line, "the wait ended");
            life.Update();
            Thread.Sleep(16);
        }
    }

    // What the mock's `fire` answers; for Stopping that is how its wait for SaveDone ended.
    static string Fire(params string[] args)
    {
        var start = new ProcessStartInfo(mockProgram) { RedirectStandardOutput = true };
        foreach (var a in args.Prepend("fire"))
            start.ArgumentList.Add(a);
        using (var p = Process.Start(start))
            return p.StandardOutput.ReadToEnd().Trim();
    }

    // A write that ends when the test says so, in the queue where WriteAsync puts its own.
    static void HeldWrite(Saves saves, Func<RuyaResult> write)
    {
        typeof(Saves).GetMethod("Queue", BindingFlags.NonPublic | BindingFlags.Instance).Invoke(saves, new object[] { write });
    }

    static void LifeTest(string mock)
    {
        mockProgram = mock;
        var life = new Lifecycle();
        Until(life, () => Fire("background", "0") == "ok"); // once the library has registered
        Until(life, () => life.Background);
        Is(life.Resumes, 0u);
        Is(Fire("resume", "7000"), "ok");
        Until(life, () => life.Resumes == 1);
        Check(!life.Background && !life.Stopping);
        Is(life.PausedMs, 7000L);

        // A frame in which nothing changes makes no garbage.
        long before = GC.GetAllocatedBytesForCurrentThread();
        bool changed = false;
        for (int i = 0; i < 1000; i++)
            changed |= life.Update();
        long made = GC.GetAllocatedBytesForCurrentThread() - before;
        Check(!changed);
        Is(made, 0L);

        Is(Saves.Open("one", out var one), RuyaResult.Ok);
        Is(Saves.Open("two", out var two), RuyaResult.Ok);
        // A call with no Saves at all would answer while a write runs: it must not compile. Saved(null) is said on purpose.
        foreach (var saidSaved in typeof(Lifecycle).GetMethods().Where(m => m.Name == "Saved"))
            Check(saidSaved.GetParameters().Length > 0 && !saidSaved.GetParameters()[0].IsDefined(typeof(ParamArrayAttribute)));
        Check(life.Saved(null, null).IsCompleted);
        Check(life.Saved(one, two).IsCompleted); // without a stop it does nothing, also not for the next one

        // The console hears "saved" when the writes of both have ended, though one of them failed.
        using var firstMayEnd = new ManualResetEventSlim();
        using var secondMayEnd = new ManualResetEventSlim();
        HeldWrite(one, () => { firstMayEnd.Wait(); throw new InvalidOperationException("a write that failed"); });
        HeldWrite(two, () => { secondMayEnd.Wait(); return RuyaResult.Ok; });
        var console = Task.Run(() => Fire("stopping", "30000"));
        Until(life, () => life.Stopping);
        Check(life.MsLeft > 5000 && life.MsLeft <= 30000);
        var last = two.WriteAsync(new SaveInfo { Slot = "closing" }, Bytes("last"));
        var clock = Stopwatch.StartNew();
        var saved = life.Saved(one, null, two);
        Check(clock.ElapsedMilliseconds < 1000 && !saved.IsCompleted); // it does not hold the game's thread
        Check(!console.Wait(500));
        firstMayEnd.Set();
        Check(!console.Wait(500));
        Check(!last.IsCompleted);
        secondMayEnd.Set();
        Is(console.Result, "saved");
        Check(last.IsCompleted);
        Is(last.Result, RuyaResult.Ok);
        Check(saved.Wait(10000));
        Check(life.Saved(null).Wait(10000) && life.Saved(one, null).Wait(10000)); // a game without a Saves
        Check(!life.Update() && life.Stopping);

        // The guide's example, on the same stop.
        var example = new Example();
        example.Load();
        clock.Restart();
        while (!example.MustQuit(Bytes("the end")))
        {
            Check(clock.Elapsed.TotalSeconds < 60);
            Thread.Sleep(16);
        }
        example.Close();
        example = new Example();
        Check(example.Load().SequenceEqual(Bytes("the end")));
        example.Close();
        Is(Library.Problem, null);
    }

    // ---- ROMs against the mock (tests/scenario.json).

    const string Disc = "0123456789abcdef0123456789abcdef";
    const string Cart = "fedcba9876543210fedcba9876543210";
    const string Other = "00112233445566778899aabbccddeeff";

    static string mockProgram;

    static string Sha1(string text)
    {
        using (var sha = SHA1.Create())
            return Convert.ToHexString(sha.ComputeHash(Bytes(text))).ToLowerInvariant();
    }

    static void Run(string program, params string[] args)
    {
        var start = new ProcessStartInfo(program) { RedirectStandardOutput = true };
        foreach (var a in args)
            start.ArgumentList.Add(a);
        using (var p = Process.Start(start))
        {
            var said = p.StandardOutput.ReadToEnd();
            p.WaitForExit();
            if (p.ExitCode != 0)
                throw new Exception($"{program} {string.Join(" ", args)}: {p.ExitCode} {said}");
        }
    }

    static void Answer(params string[] args) => Run(mockProgram, args.Prepend("answer").ToArray());

    static void Drive(string state, string id)
    {
        Run("dbus-send", "--session", "--print-reply", "--dest=org.ruyaos.Platform1Mock", "/org/ruyaos/Platform1Mock",
            "org.ruyaos.Platform1Mock.SetDriveLocation", "string:" + state, "string:" + id);
    }

    static RuyaResult End(RomAsk ask)
    {
        var result = ask.Wait(60000);
        Is(ask.Poll(), result);
        return result;
    }

    static Rom Taken(RuyaResult asked, RomAsk ask, [CallerLineNumber] int line = 0)
    {
        Is(asked, RuyaResult.Ok, line);
        Is(End(ask), RuyaResult.Ok, line);
        Is(ask.Take(out var rom), RuyaResult.Ok, line);
        ask.Dispose();
        return rom;
    }

    static void RomsTest(string mock)
    {
        mockProgram = mock;

        // Started: test-csharp.sh has the mock launch this program with the cartridge.
        var rom = Taken(Roms.Started(null, out var ask), ask);
        Is(rom.Info.Id, Cart);
        Is(rom.Info.SystemId, "nes");
        Is(rom.Info.Sha1, Sha1("cart"));
        Is(rom.Read(0, 100, out var got), RuyaResult.Ok);
        Check(got.SequenceEqual(Bytes("cart")));
        Is(Saves.OpenRom(rom.Info, out var saves), RuyaResult.Ok);
        Is(saves.Write(new SaveInfo { Slot = "a" }, got), RuyaResult.Ok);
        Check(Directory.Exists(Path.Combine(Environment.GetEnvironmentVariable("XDG_DATA_HOME"), "saves",
                                            "rom-" + Sha1("cart"), "a")));
        saves.Dispose();
        rom.Dispose();

        ExampleDrive();

        Is(Roms.List("psx", false, out ask), RuyaResult.Ok);
        Is(End(ask), RuyaResult.NotAllowed);
        ask.Dispose();

        // Canceled.
        Is(Roms.Pick("psx", out ask), RuyaResult.Ok);
        Answer("deny");
        Is(End(ask), RuyaResult.Canceled);
        Is(ask.Take(out rom), RuyaResult.Canceled);
        Check(rom == null && ask.Info == null);
        ask.Dispose();

        // Pick, with a second question refused while the first is open.
        Is(Roms.Pick("psx", out ask), RuyaResult.Ok);
        Is(ask.Poll(), RuyaResult.Pending);
        Is(ask.Take(out rom), RuyaResult.Pending);
        Is(Roms.Pick("psx", out var second), RuyaResult.Busy);
        Check(second == null);
        Answer("once", Disc);
        rom = Taken(RuyaResult.Ok, ask);
        Is(rom.Info.Id, Disc);
        Is(rom.Info.Title, "Mock Disc – Ø");
        Is(rom.Info.Members, 2u);
        Is(rom.Info.Discs, 1u);
        Is(rom.Info.Sha1, Sha1("data track"));
        Is(rom.MemberName(0), "Mock Disc.cue");
        Is(rom.MemberName(1), "Mock Disc.bin");
        Is(rom.Path(out var path), RuyaResult.Ok);
        Check(path.EndsWith("/Mock Disc.cue"));
        Check(File.ReadAllText(path).Contains("Mock Disc.bin"));
        Is(rom.Read(1, 100, out got), RuyaResult.Ok);
        Check(got.SequenceEqual(Bytes("data track")));
        rom.Dispose();
        Check(!Directory.Exists(Path.GetDirectoryName(path)));

        // By hash.
        Is(Roms.Hash("nes", new[] { Sha1("none of them"), Sha1("other") }, out ask), RuyaResult.Ok);
        Answer("once", Other);
        rom = Taken(RuyaResult.Ok, ask);
        Is(rom.Info.Id, Other);
        rom.Dispose();

        // The list, after the player's yes.
        Is(Roms.List(null, true, out ask), RuyaResult.Ok);
        Answer("once");
        Is(End(ask), RuyaResult.Ok);
        Is(ask.TakeList(out var list), RuyaResult.Ok);
        Is(ask.TakeList(out var none), RuyaResult.Invalid);
        Check(none == null);
        ask.Dispose();
        Is(string.Join(" ", list.Select(i => i.Id).OrderBy(i => i)), $"{Other} {Disc} {Cart}");
        var other = list.Single(i => i.Id == Other);
        Is(other.Title, "Other Cart");
        Check(other.Available);

        // A drive that is away, and the player's "Try again".
        Drive("present", Other);
        Drive("absent", Other);
        Is(Roms.Open(other, out ask), RuyaResult.Ok);
        Is(End(ask), RuyaResult.Unavailable);
        var about = ask.Info;
        Is(about.Id, Other);
        Is(about.Title, "Other Cart");
        Drive("present", Other);
        Is(Roms.Open(about, out var retry), RuyaResult.Ok);
        ask.Dispose();
        Taken(RuyaResult.Ok, retry).Dispose();
        Drive("none", "");

        // A ROM in a field stays; one that is dropped is closed by the garbage collector: its path goes.
        var kept = HoldRom(other);
        Collect();
        Is(File.ReadAllText(kept), "other");
        held = null;
        Collect();
        Check(!File.Exists(kept) && !Directory.Exists(Path.GetDirectoryName(kept)));

        // A forgotten question is freed too: the next one is not "busy".
        ForgetAsk();
        Collect();
        Is(Roms.Pick("psx", out ask), RuyaResult.Ok);
        ask.Dispose();
        ask.Dispose();
    }

    static Rom held;

    [MethodImpl(MethodImplOptions.NoInlining)]
    static string HoldRom(RomInfo info)
    {
        held = Taken(Roms.Open(info, out var ask), ask);
        Is(held.Path(out var path), RuyaResult.Ok);
        return path;
    }

    // The guide's example with its drive away and back: the launched cartridge.
    static void ExampleDrive()
    {
        Drive("present", Cart);
        Drive("absent", Cart);
        var example = new Example();
        example.AskForRom();
        Frames(example, () => example.DriveAway);
        example.Update(); // the next frame keeps the ask
        Check(example.DriveAway && example.Playing == null);
        Drive("present", Cart);
        example.TryAgain();
        Check(!example.DriveAway);
        Frames(example, () => example.Playing != null);
        Is(File.ReadAllText(example.Playing), "cart");
        example.Close();
        Drive("none", "");
    }

    static void Frames(Example example, Func<bool> done)
    {
        var clock = Stopwatch.StartNew();
        while (!done())
        {
            Check(clock.Elapsed.TotalSeconds < 60);
            example.Update();
            Thread.Sleep(16);
        }
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    static void ForgetAsk()
    {
        Is(Roms.Pick("psx", out _), RuyaResult.Ok);
    }
}
