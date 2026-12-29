// SPDX-License-Identifier: CC0-1.0
/*
 * Saves, ROMs, who is playing, "save now" and controller seats on RuyaOS from C#: Unity, Godot with C#, or any .NET
 * program. Copy this one file into your project and ship libruya.so (make -C sdk) with your game; there is nothing else
 * to install. It needs C# 9 and .NET Standard 2.1. The guide is docs/developers/engines.md.
 *
 * No public type here is called Input or Player, which clash in Unity and in Godot (Pads, RuyaPlayer).
 *
 * It calls ruya-saves, ruya-roms, ruya-players, ruya-lifecycle and ruya-input (the headers in sdk/) and keeps their rules:
 *   - An expected outcome is a RuyaResult, never an exception. Test `== RuyaResult.Ok`. Exceptions are for a
 *     mistake in your program only: a null argument, a text with a NUL in it, use after Dispose.
 *   - Without libruya.so (your editor on Windows, a PC) every call answers NotOnRuyaOS and nothing throws.
 *     Nothing here logs. RuyaPlayers, Pads and Lifecycle.Update have no result: they give one "Player 1", seat 0 and
 *     no news.
 *   - A method that fails gives null for what it was to give.
 *
 * Experimental: names may change; your app carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#nullable disable
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Ruya
{
    /// <summary>
    /// How a call ended. An error has the number of the C library (a negative errno), also one without a name
    /// here: <c>(int)result</c> shows it, and it is never Ok. A later version may name more numbers: give a switch
    /// a default.
    /// </summary>
    public enum RuyaResult
    {
        Ok = 0,
        /// <summary>Not there yet: poll again in the next frame.</summary>
        Pending = 1,
        /// <summary>The console does not see a sandboxed app of a signed-in player.</summary>
        NotAnApp = -1,
        /// <summary>There is no such save or ROM. Only after this may a game start a new save by itself.</summary>
        NotFound = -2,
        Io = -5,
        /// <summary>No memory, or no file handle left.</summary>
        NoMemory = -12,
        /// <summary>You hold no permission for this now, or another player is signed in.</summary>
        NotAllowed = -13,
        /// <summary>A question is open already, another writer has the slot, or the console stayed busy.</summary>
        Busy = -16,
        /// <summary>The ROM's drive is not connected: offer a button "Try again", never retry by yourself.</summary>
        Unavailable = -19,
        IsFolder = -21,
        /// <summary>A name, a text or a number the rules refuse.</summary>
        Invalid = -22,
        TooManyFiles = -24,
        TooBig = -27,
        NoSpace = -28,
        /// <summary>No libruya.so, no console, or your manifest lacks the permission for it.</summary>
        NotOnRuyaOS = -38,
        /// <summary>Nothing whole is in the slot.</summary>
        Damaged = -74,
        /// <summary>Made by another version: the compat id or the format does not fit.</summary>
        Unsupported = -95,
        /// <summary>No ROM was given. Not always the player's no: never store it, never ask again in a loop.</summary>
        Canceled = -125,
    }

    /// <summary>The C library itself.</summary>
    public static class Library
    {
        static string problem;

        /// <summary>
        /// Why libruya.so did not load or lacks a call, after a NotOnRuyaOS: the first such error, or null. It is
        /// never logged by itself. Null with NotOnRuyaOS: the library is there, the console or the permission is not.
        /// </summary>
        public static string Problem => problem;

        internal static void Note(string error)
        {
            Interlocked.CompareExchange(ref problem, error, null);
        }
    }

    // ---- Saves (sdk/ruya-saves.h).

    public enum SaveKind
    {
        /// <summary>Progress, in your own format: every later version of your game reads it.</summary>
        Save = 0,
        /// <summary>A memory image: only a build that names its Compat id can load it.</summary>
        State = 1,
    }

    /// <summary>What a slot says about itself. Slot is required, and Compat for a state.</summary>
    public sealed class SaveInfo
    {
        public SaveKind Kind;
        /// <summary>The folder's name: [a-z0-9][a-z0-9._-]{0,31}.</summary>
        public string Slot;
        /// <summary>One plain line, at most 80 characters.</summary>
        public string Title;
        /// <summary>The same, at most 120.</summary>
        public string Progress;
        public ulong PlaySeconds;
        /// <summary>True when the game saved by itself.</summary>
        public bool Autosave;
        /// <summary>[A-Za-z0-9._+-]{1,64}: "examplecore-4.1".</summary>
        public string Compat;
        /// <summary>A save only: "sram" for a cartridge's raw battery memory.</summary>
        public string FormatId;
        /// <summary>A PNG of the moment, at most 1280 x 720 and 1 MiB.</summary>
        public byte[] Picture;

        internal SaveInfo Copy()
        {
            var copy = (SaveInfo)MemberwiseClone();
            copy.Picture = (byte[])Picture?.Clone();
            return copy;
        }
    }

    /// <summary>One slot of Saves.List.</summary>
    public sealed class SaveSlot
    {
        public SaveKind Kind;
        public string Slot, Title, Progress, Compat, FormatId;
        public ulong PlaySeconds;
        public bool Autosave;
        /// <summary>Seconds since 1970, by the console's clock.</summary>
        public ulong SavedAt;
        /// <summary>The bytes Saves.Read gives.</summary>
        public ulong Size;
        /// <summary>The PNG's path until the slot is written again, or null.</summary>
        public string PicturePath;
        /// <summary>This build can load it. False with a Compat, and not Damaged: "Made by another version".</summary>
        public bool Fits;
        /// <summary>
        /// Its description cannot be read: only Slot is set. Fits and Damaged both false and Compat null: a newer
        /// version of the format made it, only Slot is set, and Write refuses that slot.
        /// </summary>
        public bool Damaged;
    }

    /// <summary>
    /// The saves of one game. Any thread may use it. A write waits for the disk (tens of milliseconds): WriteAsync
    /// does not make your thread wait. The writes and removes of one Saves go one after another, in the order you
    /// make them, and Read, List and Dispose first wait for them. Dispose it before your program ends, also on a
    /// SIGTERM, or a write still under way is lost. Keep one Saves for a game: another one does not wait for this
    /// one's writes.
    /// </summary>
    public sealed class Saves : IDisposable
    {
        public const long MaxSaveBytes = 256L << 20;
        public const long MaxStateBytes = 1024L << 20;
        public const int MaxPictureBytes = 1 << 20;
        public const int MaxSlots = 100;

        readonly Native.SavesHandle handle;
        readonly object gate = new object();
        Task lastWrite = Task.CompletedTask;
        bool disposed;

        Saves(Native.SavesHandle handle)
        {
            this.handle = handle;
        }

        /// <summary>
        /// Opens the saves of your game. <paramref name="game"/> is null when your app is one game, else your own
        /// id for it, [a-z0-9][a-z0-9._-]{0,63}. <paramref name="accepts"/> are the Compat ids this build can load.
        /// NotFound here means there is no data folder; do not write.
        /// </summary>
        public static RuyaResult Open(string game, out Saves saves, string[] accepts = null, string gameTitle = null)
        {
            saves = null;
            try
            {
                using (var pool = new Native.Pool())
                {
                    var options = pool.Options(accepts, gameTitle);
                    int r = Native.ruya_saves_open(pool.Text(game), ref options, out var opened);
                    return Keep(r, opened, out saves);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// The saves for a ROM: <paramref name="sha1"/> is RomInfo.Sha1 (never RomInfo.Id, never a hash you make),
        /// <paramref name="system"/> RomInfo.SystemId. Both are null for a ROM from a path: a port uses Open.
        /// </summary>
        public static RuyaResult OpenRom(string sha1, string system, out Saves saves, string title = null,
                                         string[] accepts = null)
        {
            saves = null;
            if (sha1 == null)
                throw new ArgumentNullException(nameof(sha1));
            if (system == null)
                throw new ArgumentNullException(nameof(system));
            try
            {
                using (var pool = new Native.Pool())
                {
                    var options = pool.Options(accepts, null);
                    int r = Native.ruya_saves_open_rom(pool.Text(sha1), pool.Text(system), pool.Text(title),
                                                       ref options, out var opened);
                    return Keep(r, opened, out saves);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// The same for a ROM you hold. Invalid for one without a Sha1 or a SystemId (from a path): a port uses Open.
        /// </summary>
        public static RuyaResult OpenRom(RomInfo info, out Saves saves, string[] accepts = null)
        {
            saves = null;
            if (info == null)
                throw new ArgumentNullException(nameof(info));
            if (info.Sha1 == null || info.SystemId == null)
                return RuyaResult.Invalid;
            return OpenRom(info.Sha1, info.SystemId, out saves, info.Title, accepts);
        }

        static RuyaResult Keep(int r, Native.SavesHandle opened, out Saves saves)
        {
            saves = r < 0 ? null : new Saves(opened);
            return Native.Of(r);
        }

        /// <summary>
        /// Writes a slot, whole or not at all, and returns when it is done. Ok: it is on the disk. Anything else:
        /// tell the player. It does write over a slot you cannot load, and over a damaged one: see Read. It does not
        /// write over a slot that a newer version of the format made (Unsupported).
        /// </summary>
        public RuyaResult Write(SaveInfo info, byte[] data)
        {
            return Write(info, data, out _);
        }

        /// <summary>
        /// The same Write, in a worker thread: it returns at once, and the task has the result. It copies
        /// <paramref name="info"/> and <paramref name="data"/>, so you may use your buffer again. Look at the
        /// result. Use Write where you need to know that the picture was left out.
        /// Each call keeps its copy until it is written, without a limit, and Dispose waits for all of them, while
        /// after Close app the player is offered Force quit after 5 seconds. So start no new save of a slot while
        /// its last one runs: keep the newest data and write that afterwards.
        /// </summary>
        public Task<RuyaResult> WriteAsync(SaveInfo info, byte[] data)
        {
            if (info == null)
                throw new ArgumentNullException(nameof(info));
            if (data == null)
                throw new ArgumentNullException(nameof(data));
            var copy = info.Copy();
            var bytes = (byte[])data.Clone();
            return Queue(() => WriteNow(copy, bytes, out _));
        }

        /// <summary><paramref name="pictureLeftOut"/>: it is saved, but the picture is no PNG or too big.</summary>
        public RuyaResult Write(SaveInfo info, byte[] data, out bool pictureLeftOut)
        {
            if (info == null)
                throw new ArgumentNullException(nameof(info));
            if (data == null)
                throw new ArgumentNullException(nameof(data));
            var leftOut = false;
            var result = Queue(() => WriteNow(info, data, out leftOut)).GetAwaiter().GetResult();
            pictureLeftOut = leftOut;
            return result;
        }

        // One write after another: two at once give Busy, and the older one could be the one that stays.
        Task<RuyaResult> Queue(Func<RuyaResult> write)
        {
            lock (gate)
            {
                if (disposed)
                    throw new ObjectDisposedException(nameof(Saves));
                var next = lastWrite.ContinueWith(_ => write(), CancellationToken.None,
                                                  TaskContinuationOptions.DenyChildAttach, TaskScheduler.Default);
                lastWrite = next;
                return next;
            }
        }

        /// <summary>Ends with the last write or remove asked so far; one waits for the other.</summary>
        internal Task Pending
        {
            get
            {
                lock (gate)
                    return lastWrite;
            }
        }

        // Waits for the writes asked so far, also for one that threw.
        void Settle()
        {
            Task.WaitAny(Pending);
        }

        RuyaResult WriteNow(SaveInfo info, byte[] data, out bool pictureLeftOut)
        {
            pictureLeftOut = false;
            try
            {
                using (var pool = new Native.Pool())
                {
                    var native = new Native.ruya_save_info
                    {
                        kind = (int)info.Kind,
                        slot = pool.Text(info.Slot),
                        title = pool.Text(info.Title),
                        progress = pool.Text(info.Progress),
                        play_seconds = info.PlaySeconds,
                        autosave = info.Autosave ? 1 : 0,
                        compat = pool.Text(info.Compat),
                        format_id = pool.Text(info.FormatId),
                        picture = pool.Bytes(info.Picture),
                        picture_len = (UIntPtr)(info.Picture?.Length ?? 0),
                    };
                    int r = Native.ruya_saves_write(handle, ref native, data, (UIntPtr)data.Length);
                    pictureLeftOut = r > 0;
                    return Native.Of(r);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// Reads a slot. Start a new game by itself only after NotFound. After any other error, or when you cannot
        /// parse the bytes, ask the player before you write this slot: two writes replace all that is in it.
        /// </summary>
        public RuyaResult Read(SaveKind kind, string slot, out byte[] data)
        {
            return Read(kind, slot, out data, out _);
        }

        /// <summary><paramref name="previous"/>: the last save was damaged and this is the one before it.</summary>
        public RuyaResult Read(SaveKind kind, string slot, out byte[] data, out bool previous)
        {
            data = null;
            previous = false;
            if (slot == null)
                throw new ArgumentNullException(nameof(slot));
            Settle();
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_saves_read(handle, (int)kind, pool.Text(slot), out var buffer, out var len);
                    if (r < 0)
                        return Native.Of(r);
                    previous = r > 0;
                    return Native.Take(buffer, len, out data);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>The game's slots, the newest first. No slot: Ok and an empty array.</summary>
        public RuyaResult List(SaveKind kind, out SaveSlot[] slots)
        {
            slots = null;
            Settle();
            try
            {
                int r = Native.ruya_saves_list(handle, (int)kind, out var list, out var count);
                if (r < 0)
                    return Native.Of(r);
                try
                {
                    var all = new SaveSlot[(int)count.ToUInt32()];
                    for (int i = 0; i < all.Length; i++)
                        all[i] = Copy(Native.At<Native.ruya_save_item>(list, i));
                    slots = all;
                }
                finally
                {
                    Native.ruya_saves_list_free(list, count);
                }
                return RuyaResult.Ok;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        static SaveSlot Copy(Native.ruya_save_item item)
        {
            return new SaveSlot
            {
                Kind = (SaveKind)item.info.kind,
                Slot = Native.Text(item.info.slot),
                Title = Native.Text(item.info.title),
                Progress = Native.Text(item.info.progress),
                PlaySeconds = item.info.play_seconds,
                Autosave = item.info.autosave != 0,
                Compat = Native.Text(item.info.compat),
                FormatId = Native.Text(item.info.format_id),
                SavedAt = item.saved_at,
                Size = item.size,
                PicturePath = Native.Text(item.picture_path),
                Fits = item.fits != 0,
                Damaged = item.damaged != 0,
            };
        }

        /// <summary>Deletes a slot, after the writes asked before it. Ask the player first, with Cancel focused.</summary>
        public RuyaResult Remove(SaveKind kind, string slot)
        {
            if (slot == null)
                throw new ArgumentNullException(nameof(slot));
            // In the queue: a write that runs beside it gets Busy.
            return Queue(() => RemoveNow(kind, slot)).GetAwaiter().GetResult();
        }

        RuyaResult RemoveNow(SaveKind kind, string slot)
        {
            try
            {
                using (var pool = new Native.Pool())
                    return Native.Of(Native.ruya_saves_remove(handle, (int)kind, pool.Text(slot)));
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>Waits for every write asked so far, then closes.</summary>
        public void Dispose()
        {
            lock (gate)
                disposed = true;
            Settle();
            handle.Dispose();
        }
    }

    // ---- ROMs (sdk/ruya-roms.h).

    /// <summary>
    /// What the console knows of a ROM. A text it does not know is null; from a path only Members and Available
    /// are set.
    /// </summary>
    public sealed class RomInfo
    {
        /// <summary>The console's entry. Not the name of a save: it changes when the ROM is imported again.</summary>
        public string Id;
        /// <summary>The name of its saves (Saves.OpenRom). Null for a ROM from a path: a port uses Saves.Open.</summary>
        public string Sha1;
        public string Title;
        /// <summary>"snes". Null for a ROM from a path: a port uses Saves.Open.</summary>
        public string SystemId;
        public string Region;
        /// <summary>Bytes to skip in member 0 before the dump (a copier header), or 0.</summary>
        public uint Header;
        /// <summary>Files; member 0 is the one to open.</summary>
        public uint Members;
        public uint Discs;
        /// <summary>False: its drive was not there when this was read.</summary>
        public bool Available;
        /// <summary>False: the title is only the file's name.</summary>
        public bool Identified;
    }

    /// <summary>
    /// Asking for ROMs. Each call starts a question: Ok and a RomAsk, which you poll once per frame and always
    /// dispose. Never ask again by yourself after an error: wait for a button. Each returns at once, but FromPath
    /// may wait for a disk. Any thread may call.
    /// </summary>
    public static class Roms
    {
        public const int MaxSha1s = 16;
        public const int MaxMembers = 128;

        /// <summary>
        /// The ROM the player started your app with; shows nothing. NotFound after about 8 seconds: none. Call it
        /// once, at the start. <paramref name="system"/> may be null: any.
        /// </summary>
        public static RuyaResult Started(string system, out RomAsk ask)
        {
            ask = null;
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_started(pool.Text(system), out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>The same, and else the console's picker.</summary>
        public static RuyaResult StartedOrPick(string system, out RomAsk ask)
        {
            ask = null;
            if (system == null)
                throw new ArgumentNullException(nameof(system));
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_started_or_pick(pool.Text(system), out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>The console's picker: for a button "Choose a game".</summary>
        public static RuyaResult Pick(string system, out RomAsk ask)
        {
            ask = null;
            if (system == null)
                throw new ArgumentNullException(nameof(system));
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_pick(pool.Text(system), out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// For a port: the player's copy of one game. <paramref name="sha1s"/> are all its dumps you can use (1 to
        /// 16, the best first), each without a copier header.
        /// </summary>
        public static RuyaResult Hash(string system, string[] sha1s, out RomAsk ask)
        {
            ask = null;
            if (system == null)
                throw new ArgumentNullException(nameof(system));
            if (sha1s == null || Array.IndexOf(sha1s, null) >= 0)
                throw new ArgumentNullException(nameof(sha1s));
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_hash(pool.Text(system), pool.Texts(sha1s), (UIntPtr)sha1s.Length,
                                                  out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// The list of a system, or of everything (null); take it with RomAsk.TakeList. With
        /// <paramref name="mayAsk"/> false: NotAllowed when the player never allowed it. Use true only after a
        /// press. Read the list again whenever you show it.
        /// </summary>
        public static RuyaResult List(string system, bool mayAsk, out RomAsk ask)
        {
            ask = null;
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_list(pool.Text(system), mayAsk ? 1 : 0, out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>Opens a ROM of a list, or again after Unavailable when the player presses "Try again".</summary>
        public static RuyaResult Open(RomInfo info, out RomAsk ask)
        {
            ask = null;
            if (info == null)
                throw new ArgumentNullException(nameof(info));
            try
            {
                using (var pool = new Native.Pool())
                {
                    var native = pool.Info(info);
                    int r = Native.ruya_roms_open(ref native, out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// A file by its path: ${rom} of a .play, or a file on a PC. The ask is over when this returns. It may wait
        /// for a disk: not in the thread that draws.
        /// </summary>
        public static RuyaResult FromPath(string path, out RomAsk ask)
        {
            ask = null;
            if (path == null)
                throw new ArgumentNullException(nameof(path));
            try
            {
                using (var pool = new Native.Pool())
                {
                    int r = Native.ruya_roms_from_path(pool.Text(path), out var asked);
                    return RomAsk.Keep(r, asked, out ask);
                }
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }
    }

    /// <summary>
    /// A question on its way. Use it in one thread at a time. Dispose it, also in the middle: the console's card
    /// then closes.
    /// </summary>
    public sealed class RomAsk : IDisposable
    {
        readonly Native.AskHandle handle;

        RomAsk(Native.AskHandle handle)
        {
            this.handle = handle;
        }

        internal static RuyaResult Keep(int r, Native.AskHandle asked, out RomAsk ask)
        {
            ask = r < 0 ? null : new RomAsk(asked);
            return Native.Of(r);
        }

        /// <summary>
        /// Ok: the answer is there, take it. Pending: not yet. Anything else: it ended without one. Cheap: call it
        /// every frame. A question to the player can take 10 minutes; say "Loading".
        /// </summary>
        public RuyaResult Poll()
        {
            try
            {
                return Ended(Native.ruya_roms_poll(handle));
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// Poll that waits up to <paramref name="milliseconds"/> (-1: until it ends). Never in the thread that
        /// draws.
        /// </summary>
        public RuyaResult Wait(int milliseconds)
        {
            try
            {
                return Ended(Native.ruya_roms_wait(handle, milliseconds));
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        static RuyaResult Ended(int r)
        {
            return r == 0 ? RuyaResult.Pending : Native.Of(r);
        }

        /// <summary>
        /// The ROM, yours to dispose. Pending: not yet. Invalid: taken already, or it was a list. Close it as soon
        /// as you can: an open ROM blocks Eject.
        /// </summary>
        public RuyaResult Take(out Rom rom)
        {
            rom = null;
            try
            {
                int r = Native.ruya_roms_take(handle, out var taken);
                if (r == Native.Again)
                    return RuyaResult.Pending;
                if (r < 0)
                    return Native.Of(r);
                var info = Native.Info(Native.ruya_roms_info(taken));
                GC.KeepAlive(taken); // the record is the ROM's: it must live until it is copied
                rom = new Rom(taken, info);
                return RuyaResult.Ok;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>The list, by system and title. An empty one is an empty array.</summary>
        public RuyaResult TakeList(out RomInfo[] roms)
        {
            roms = null;
            try
            {
                int r = Native.ruya_roms_take_list(handle, out var list, out var count);
                if (r == Native.Again)
                    return RuyaResult.Pending;
                if (r < 0)
                    return Native.Of(r);
                try
                {
                    var all = new RomInfo[(int)count.ToUInt32()];
                    for (int i = 0; i < all.Length; i++)
                        all[i] = Native.Info(Native.At<Native.ruya_rom_info>(list, i));
                    roms = all;
                }
                finally
                {
                    Native.ruya_roms_list_free(list, count);
                }
                return RuyaResult.Ok;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>
        /// Which ROM it was about, after an error in opening it: for Unavailable, to say its Title (which can be
        /// null) and to offer "Try again" with Roms.Open. Null when the ask ended before a ROM was chosen, or did
        /// not end with an error.
        /// </summary>
        public RomInfo Info
        {
            get
            {
                try
                {
                    var record = Native.ruya_roms_ask_info(handle);
                    var info = record == IntPtr.Zero ? null : Native.Info(record);
                    GC.KeepAlive(handle); // the record is the ask's
                    return info;
                }
                catch (Exception e) when (Native.IsAbsent(e))
                {
                    return null;
                }
            }
        }

        public void Dispose()
        {
            handle.Dispose();
        }
    }

    /// <summary>
    /// An open ROM; a set (cue, gdi, m3u) is one ROM. Use it in one thread at a time. It stays readable until you
    /// dispose it or drop it: keep the Rom in a field for as long as anything uses its path or files. The garbage
    /// collector closes a Rom you no longer reference, at any time.
    /// </summary>
    public sealed class Rom : IDisposable
    {
        readonly Native.RomHandle handle;

        internal Rom(Native.RomHandle handle, RomInfo info)
        {
            this.handle = handle;
            Info = info;
        }

        /// <summary>A copy, yours to keep.</summary>
        public RomInfo Info { get; }

        /// <summary>
        /// The ROM's path under its real name, for a core that opens files; a set's other files are beside it. The
        /// path dies with the ROM: it works while you hold this Rom and have not disposed it, and only in this
        /// process. Never resolve its links, never store it, write no save beside it. May wait for a disk.
        /// </summary>
        public RuyaResult Path(out string path)
        {
            path = null;
            try
            {
                int r = Native.ruya_roms_path(handle, out var lent);
                if (r >= 0)
                    path = Native.Text(lent);
                GC.KeepAlive(handle); // the text is the ROM's
                return Native.Of(r);
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>A member's file name, or null.</summary>
        public string MemberName(uint member)
        {
            try
            {
                var name = Native.Text(Native.ruya_roms_member_name(handle, member));
                GC.KeepAlive(handle);
                return name;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return null;
            }
        }

        /// <summary>
        /// A member whole, from its first byte (see RomInfo.Header). TooBig when it is larger than
        /// <paramref name="max"/>: give the most your machine can use. May wait for a disk (a whole disc takes a
        /// while): not in the thread that draws.
        /// </summary>
        public RuyaResult Read(uint member, int max, out byte[] data)
        {
            data = null;
            if (max < 0)
                throw new ArgumentOutOfRangeException(nameof(max));
            try
            {
                int r = Native.ruya_roms_read(handle, member, (UIntPtr)max, out var buffer, out var len);
                return r < 0 ? Native.Of(r) : Native.Take(buffer, len, out data);
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }

        /// <summary>Closes its files; its path stops working. May wait for a disk.</summary>
        public void Dispose()
        {
            handle.Dispose();
        }
    }

    // ---- Who is playing (sdk/ruya-players.h).

    /// <summary>Where the players come from. For a debug line: a game draws the players it got.</summary>
    public enum PlayersSource
    {
        /// <summary>The console has not answered yet.</summary>
        NotYet = 0,
        /// <summary>The console said so. It stays, also while the console does not answer.</summary>
        Console = 1,
        /// <summary>No libruya.so, no console, or your manifest lacks the permission.</summary>
        NoConsole = 2,
    }

    /// <summary>One player, as of the Update that gave it. Yours to keep: it never changes.</summary>
    public sealed class RuyaPlayer
    {
        /// <summary>The seat, 1 to 4: "Player 2", in the player's language. Pad n belongs to slot n.</summary>
        public int Slot { get; internal set; }
        /// <summary>
        /// This seat has no controller now. Show it; never keep slot 1 from playing because of it.
        /// </summary>
        public bool Away { get; internal set; }
        /// <summary>0xRRGGBB. Two players can have the same one: always show the number too.</summary>
        public uint Color { get; internal set; }
        /// <summary>
        /// Another number: another person may sit here now. Compare this, never Slot alone. It is no identity: it
        /// counts within this run of your game, and somebody who comes back has another one too. Never 0 and never
        /// given twice.
        /// </summary>
        public uint Person { get; internal set; }
        /// <summary>Planned: true when this person shows you their name.</summary>
        public bool Shared { get; internal set; }
        /// <summary>While Shared is false "Player 2", in English: write your own words from Slot then.</summary>
        public string Name { get; internal set; }
        /// <summary>Planned, "" while Shared is false. No proof of who it is, never the only key to a save.</summary>
        public string Id { get; internal set; }
        /// <summary>Planned, "" while Shared is false: what you ask the console for their picture with.</summary>
        public string Avatar { get; internal set; }
    }

    /// <summary>
    /// Who is playing. Keep one for as long as your game runs, and call Update once per frame. There is always
    /// somebody: until the console has answered, and without one, that is one "Player 1"; after an answer the last
    /// players stay. Any thread may use one of its
    /// own.
    /// </summary>
    public sealed class RuyaPlayers
    {
        public const int Max = 4;

        readonly byte[] record = new byte[Marshal.SizeOf<Native.ruya_players>()]; // all zero at the start
        bool absent;

        public RuyaPlayers()
        {
            // As ruya-players.c has it, for a game without the library.
            All = new[] { new RuyaPlayer { Slot = 1, Color = 0x3a5bd9, Person = 1, Name = "Player 1", Id = "", Avatar = "" } };
        }

        /// <summary>
        /// 1 to 4 players, by slot. Slots can have gaps: with 1 and 3 they are All[0] and All[1]. An Update that
        /// changes something puts a new array here and leaves the old one as it was.
        /// </summary>
        public RuyaPlayer[] All { get; private set; }

        public PlayersSource Source { get; private set; }

        /// <summary>
        /// True when something changed; the first call always says so. It never waits, and makes no garbage while
        /// nothing changes.
        /// </summary>
        public bool Update()
        {
            if (absent)
                return false;
            try
            {
                if (Native.ruya_players_update(record) <= 0)
                    return false;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                absent = true; // an exception in every frame would be slow
                Source = PlayersSource.NoConsole;
                return true;
            }
            var now = Native.Players(record);
            Source = (PlayersSource)now.source;
            var player = new[] { now.player.first, now.player.second, now.player.third, now.player.fourth };
            var all = new RuyaPlayer[now.count];
            for (int i = 0; i < all.Length; i++)
                all[i] = Copy(player[i]);
            All = all;
            return true;
        }

        static RuyaPlayer Copy(Native.ruya_player player)
        {
            return new RuyaPlayer
            {
                Slot = player.slot,
                Away = player.away != 0,
                Color = player.color,
                Person = player.person,
                Shared = player.shared != 0,
                Name = Native.Text(player.name),
                Id = Native.Text(player.id),
                Avatar = Native.Text(player.avatar),
            };
        }
    }

    // ---- Save now, you were paused, you are back (sdk/ruya-lifecycle.h).

    /// <summary>
    /// What the console does with your game. Keep one for as long as your game runs, and call Update once per frame,
    /// also while you load. Without a console everything stays false and 0. A crash, Force quit and a power cut give no
    /// notice: also save when something important happens. Any thread may use one of its own.
    /// </summary>
    public sealed class Lifecycle
    {
        Native.ruya_lifecycle now;
        bool absent;

        /// <summary>
        /// The console closes your game: write your last save, call Saved, and quit when its task has ended. It never
        /// goes back to false.
        /// </summary>
        public bool Stopping => now.stopping != 0;
        /// <summary>
        /// While Stopping: the time you can count on, counting down to 0. The console keeps its own clock, and may end
        /// your game when it is over.
        /// </summary>
        public int MsLeft => now.ms_left;
        /// <summary>You run on behind Home: draw less; sound may go on.</summary>
        public bool Background => now.background != 0;
        /// <summary>
        /// How often you came back, from a pause or from behind Home. Compare it with the last value: another one is
        /// the moment for your pause menu. There is no notice before a pause.
        /// </summary>
        public uint Resumes => now.resumes;
        /// <summary>How long that was, the last time. Your clocks ran on: check your connections.</summary>
        public long PausedMs => now.paused_ms;

        /// <summary>True when something other than MsLeft is new. It never waits, and makes no garbage.</summary>
        public bool Update()
        {
            if (absent)
                return false;
            try
            {
                return Native.ruya_lifecycle_update(ref now) > 0;
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                absent = true; // an exception in every frame would be slow
                return false;
            }
        }

        /// <summary>
        /// Call it after you asked for your last write. It waits, without your thread, until every write and remove
        /// asked before it has ended, also one that failed, and then tells the console that it may end your game. So
        /// name every Saves you use, and write nothing after it. Quit when the task has ended. Pass null when you have
        /// none: Open failed, or you write only files of your own; those must be on the disk before the call. Stopped
        /// before your save was loaded? Write nothing, call it all the same, and quit. While Stopping is false it does
        /// nothing and does not count for a later stop.
        /// </summary>
        public Task Saved(Saves first, params Saves[] more)
        {
            if (!Stopping)
                return Task.CompletedTask;
            var pending = new List<Task>();
            if (first != null)
                pending.Add(first.Pending);
            foreach (var one in more ?? Array.Empty<Saves>())
            {
                if (one != null)
                    pending.Add(one.Pending);
            }
            return Task.WhenAll(pending).ContinueWith(_ => TellSaved(), CancellationToken.None,
                                                      TaskContinuationOptions.DenyChildAttach, TaskScheduler.Default);
        }

        static void TellSaved()
        {
            try
            {
                Native.ruya_lifecycle_saved(); // up to a second, on a thread of the pool
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
            }
        }

#if NET6_0_OR_GREATER
        static readonly object sigtermGate = new object();
        static PosixSignalRegistration sigterm; // dropped, it would end with the next garbage collection
#endif

        /// <summary>
        /// From now on a SIGTERM counts as Stopping and no longer ends your program: you must quit. It is the second
        /// way in, for a console without these events, Steam and a PC. Call it once at the start; a second call is
        /// fine. After NotOnRuyaOS nothing is changed: a SIGTERM ends your program, as it does without this call. Busy,
        /// in a runtime before .NET 6 only: your engine takes the signal itself.
        /// </summary>
        public static RuyaResult CatchSigterm()
        {
            try
            {
#if NET6_0_OR_GREATER
                // .NET has a handler of its own from the start, so the library's would be refused.
                var unused = new Native.ruya_lifecycle();
                int r = Native.ruya_lifecycle_update(ref unused); // is the library there?
                if (r < 0)
                    return Native.Of(r);
                lock (sigtermGate)
                {
                    sigterm ??= PosixSignalRegistration.Create(PosixSignal.SIGTERM, signal =>
                    {
                        signal.Cancel = true;
                        Native.ruya_lifecycle_sigterm();
                    });
                }
                return RuyaResult.Ok;
#else
                return Native.Of(Native.ruya_lifecycle_catch_sigterm());
#endif
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return RuyaResult.NotOnRuyaOS;
            }
        }
    }

    // ---- Controllers (sdk/ruya-input.h).

    /// <summary>What your engine cannot know about a controller.</summary>
    public static class Pads
    {
        /// <summary>
        /// The seat of the controller at <paramref name="path"/> (/dev/input/event7): 1 for player 1, up to 4. 0
        /// when it is not known, which is a normal answer: no libruya.so, a PC, a controller that has gone, null.
        /// Call it once for each controller, when it connects, and keep the answer: it opens the device and can
        /// take some milliseconds. The seat is a label, not proof. Any thread may call.
        /// </summary>
        public static int Seat(string path)
        {
            try
            {
                using (var pool = new Native.Pool())
                    return Native.ruya_input_seat(pool.Text(path));
            }
            catch (Exception e) when (Native.IsAbsent(e))
            {
                return 0;
            }
        }
    }

    // ---- The C library. The structs and functions have their C names.

    internal static class Native
    {
        const string LibraryName = "ruya";
        internal const int Again = -11; // EAGAIN
        const ulong MaxArray = 0x7FFFFFC7;

        internal static bool IsAbsent(Exception e)
        {
            if (!(e is DllNotFoundException || e is BadImageFormatException || e is EntryPointNotFoundException))
                return false;
            Library.Note(e.Message);
            return true;
        }

        internal static RuyaResult Of(int r)
        {
            return r >= 0 ? RuyaResult.Ok : (RuyaResult)r;
        }

#pragma warning disable 0649 // the library fills them
        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_saves_options
        {
            public IntPtr accepts, game_title;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_save_info
        {
            public int kind;
            public IntPtr slot, title, progress;
            public ulong play_seconds;
            public int autosave;
            public IntPtr compat, format_id, picture;
            public UIntPtr picture_len;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_save_item
        {
            public ruya_save_info info;
            public ulong saved_at, size;
            public IntPtr picture_path;
            public int fits, damaged;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_rom_info
        {
            public IntPtr id, sha1, title, system, region;
            public uint header, members, discs;
            public int available, identified;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_player
        {
            public int slot, away;
            public uint color, person;
            public int shared;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 68)] public byte[] name;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 36)] public byte[] id;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 68)] public byte[] avatar;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] reserved;
        }

        /// <summary>The C array of RuyaPlayers.Max: not every runtime marshals an array of structs that hold arrays.</summary>
        [StructLayout(LayoutKind.Sequential)]
        internal struct FourPlayers
        {
            public ruya_player first, second, third, fourth;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_players
        {
            public uint revision;
            public int source, count;
            public FourPlayers player;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 20)] public byte[] reserved;
        }

        /// <summary>The C array of 40 bytes. As numbers it needs no conversion: the struct is lent as it is.</summary>
        [StructLayout(LayoutKind.Sequential)]
        internal struct FortyBytes
        {
            public long first, second, third, fourth, fifth;
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct ruya_lifecycle
        {
            public int stopping, ms_left, background;
            public uint resumes;
            public long paused_ms;
            public FortyBytes reserved;
        }
#pragma warning restore 0649

        internal abstract class Handle : SafeHandle
        {
            protected Handle() : base(IntPtr.Zero, true)
            {
            }

            public override bool IsInvalid => handle == IntPtr.Zero;

            protected override bool ReleaseHandle()
            {
                try
                {
                    Free(handle);
                }
                catch (Exception e) when (IsAbsent(e))
                {
                }
                return true;
            }

            protected abstract void Free(IntPtr pointer);
        }

        internal sealed class SavesHandle : Handle
        {
            protected override void Free(IntPtr pointer) => ruya_saves_close(pointer);
        }

        internal sealed class AskHandle : Handle
        {
            protected override void Free(IntPtr pointer) => ruya_roms_ask_free(pointer);
        }

        internal sealed class RomHandle : Handle
        {
            protected override void Free(IntPtr pointer) => ruya_roms_close(pointer);
        }

        /// <summary>What one call lends the library, freed when the call is over.</summary>
        internal sealed class Pool : IDisposable
        {
            readonly List<IntPtr> blocks = new List<IntPtr>();

            IntPtr Alloc(int size)
            {
                var block = Marshal.AllocHGlobal(size);
                blocks.Add(block);
                return block;
            }

            internal IntPtr Text(string text)
            {
                if (text == null)
                    return IntPtr.Zero;
                if (text.IndexOf('\0') >= 0)
                    throw new ArgumentException("a text with a NUL in it");
                var bytes = Encoding.UTF8.GetBytes(text);
                var block = Alloc(bytes.Length + 1);
                Marshal.Copy(bytes, 0, block, bytes.Length);
                Marshal.WriteByte(block, bytes.Length, 0);
                return block;
            }

            internal IntPtr Bytes(byte[] bytes)
            {
                if (bytes == null)
                    return IntPtr.Zero;
                var block = Alloc(bytes.Length);
                Marshal.Copy(bytes, 0, block, bytes.Length);
                return block;
            }

            /// <summary>The texts, and a NULL after the last.</summary>
            internal IntPtr Texts(string[] texts)
            {
                var array = Alloc((texts.Length + 1) * IntPtr.Size);
                for (int i = 0; i < texts.Length; i++)
                    Marshal.WriteIntPtr(array, i * IntPtr.Size, Text(texts[i]));
                Marshal.WriteIntPtr(array, texts.Length * IntPtr.Size, IntPtr.Zero);
                return array;
            }

            internal ruya_saves_options Options(string[] accepts, string gameTitle)
            {
                if (accepts != null && Array.IndexOf(accepts, null) >= 0)
                    throw new ArgumentNullException(nameof(accepts));
                return new ruya_saves_options
                {
                    accepts = accepts == null ? IntPtr.Zero : Texts(accepts),
                    game_title = Text(gameTitle),
                };
            }

            internal ruya_rom_info Info(RomInfo info)
            {
                return new ruya_rom_info
                {
                    id = Text(info.Id),
                    sha1 = Text(info.Sha1),
                    title = Text(info.Title),
                    system = Text(info.SystemId),
                    region = Text(info.Region),
                    header = info.Header,
                    members = info.Members,
                    discs = info.Discs,
                    available = info.Available ? 1 : 0,
                    identified = info.Identified ? 1 : 0,
                };
            }

            public void Dispose()
            {
                foreach (var block in blocks)
                    Marshal.FreeHGlobal(block);
                blocks.Clear();
            }
        }

        /// <summary>A copy of a C string, or null.</summary>
        internal static string Text(IntPtr text)
        {
            if (text == IntPtr.Zero)
                return null;
            int length = 0;
            while (Marshal.ReadByte(text, length) != 0)
                length++;
            var bytes = new byte[length];
            Marshal.Copy(text, bytes, 0, length);
            return Encoding.UTF8.GetString(bytes);
        }

        /// <summary>The text in a char array of a struct.</summary>
        internal static string Text(byte[] text)
        {
            int end = Array.IndexOf(text, (byte)0);
            return Encoding.UTF8.GetString(text, 0, end < 0 ? text.Length : end);
        }

        internal static ruya_players Players(byte[] record)
        {
            var pin = GCHandle.Alloc(record, GCHandleType.Pinned);
            try
            {
                return Marshal.PtrToStructure<ruya_players>(pin.AddrOfPinnedObject());
            }
            finally
            {
                pin.Free();
            }
        }

        internal static T At<T>(IntPtr array, int index)
        {
            return Marshal.PtrToStructure<T>(IntPtr.Add(array, index * Marshal.SizeOf<T>()));
        }

        internal static RomInfo Info(IntPtr record)
        {
            return Info(Marshal.PtrToStructure<ruya_rom_info>(record));
        }

        internal static RomInfo Info(ruya_rom_info record)
        {
            return new RomInfo
            {
                Id = Text(record.id),
                Sha1 = Text(record.sha1),
                Title = Text(record.title),
                SystemId = Text(record.system),
                Region = Text(record.region),
                Header = record.header,
                Members = record.members,
                Discs = record.discs,
                Available = record.available != 0,
                Identified = record.identified != 0,
            };
        }

        /// <summary>Copies a buffer the library made and frees it. More than a byte[] holds is TooBig.</summary>
        internal static RuyaResult Take(IntPtr buffer, UIntPtr len, out byte[] data)
        {
            data = null;
            try
            {
                if (len.ToUInt64() > MaxArray)
                    return RuyaResult.TooBig;
                data = new byte[(int)len.ToUInt32()];
                Marshal.Copy(buffer, data, 0, data.Length);
                return RuyaResult.Ok;
            }
            finally
            {
                free(buffer);
            }
        }

        // By its exact name: plain "libc" can find a developer PC's linker script, which is no library.
        [DllImport("libc.so.6")]
        static extern void free(IntPtr pointer);

        [DllImport(LibraryName)]
        internal static extern int ruya_saves_open(IntPtr game, ref ruya_saves_options options, out SavesHandle saves);
        [DllImport(LibraryName)]
        internal static extern int ruya_saves_open_rom(IntPtr sha1, IntPtr system, IntPtr title,
                                                       ref ruya_saves_options options, out SavesHandle saves);
        [DllImport(LibraryName)]
        internal static extern int ruya_saves_write(SavesHandle saves, ref ruya_save_info info, byte[] data, UIntPtr len);
        [DllImport(LibraryName)]
        internal static extern int ruya_saves_read(SavesHandle saves, int kind, IntPtr slot, out IntPtr data,
                                                   out UIntPtr len);
        [DllImport(LibraryName)]
        internal static extern int ruya_saves_list(SavesHandle saves, int kind, out IntPtr list, out UIntPtr count);
        [DllImport(LibraryName)]
        internal static extern void ruya_saves_list_free(IntPtr list, UIntPtr count);
        [DllImport(LibraryName)]
        internal static extern int ruya_saves_remove(SavesHandle saves, int kind, IntPtr slot);
        [DllImport(LibraryName)]
        static extern void ruya_saves_close(IntPtr saves);

        [DllImport(LibraryName)]
        internal static extern int ruya_roms_started(IntPtr system, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_started_or_pick(IntPtr system, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_pick(IntPtr system, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_hash(IntPtr system, IntPtr sha1s, UIntPtr count, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_list(IntPtr system, int may_ask, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_open(ref ruya_rom_info info, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_from_path(IntPtr path, out AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_poll(AskHandle ask);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_wait(AskHandle ask, int ms);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_take(AskHandle ask, out RomHandle rom);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_take_list(AskHandle ask, out IntPtr list, out UIntPtr count);
        [DllImport(LibraryName)]
        internal static extern void ruya_roms_list_free(IntPtr list, UIntPtr count);
        [DllImport(LibraryName)]
        internal static extern IntPtr ruya_roms_ask_info(AskHandle ask);
        [DllImport(LibraryName)]
        static extern void ruya_roms_ask_free(IntPtr ask);
        [DllImport(LibraryName)]
        internal static extern IntPtr ruya_roms_info(RomHandle rom);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_path(RomHandle rom, out IntPtr path);
        [DllImport(LibraryName)]
        internal static extern IntPtr ruya_roms_member_name(RomHandle rom, uint member);
        [DllImport(LibraryName)]
        internal static extern int ruya_roms_read(RomHandle rom, uint member, UIntPtr max, out IntPtr data,
                                                  out UIntPtr len);
        [DllImport(LibraryName)]
        static extern void ruya_roms_close(IntPtr rom);

        // A byte array is lent as it is: a call in every frame copies and allocates nothing.
        [DllImport(LibraryName)]
        internal static extern int ruya_players_update([In, Out] byte[] players);

        [DllImport(LibraryName)]
        internal static extern int ruya_lifecycle_update(ref ruya_lifecycle lifecycle);
        [DllImport(LibraryName)]
        internal static extern int ruya_lifecycle_saved();
        [DllImport(LibraryName)]
        internal static extern int ruya_lifecycle_catch_sigterm();
        [DllImport(LibraryName)]
        internal static extern void ruya_lifecycle_sigterm();

        [DllImport(LibraryName)]
        internal static extern int ruya_input_seat(IntPtr path);
    }
}
