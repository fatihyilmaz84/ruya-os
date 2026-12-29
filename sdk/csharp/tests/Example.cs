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
