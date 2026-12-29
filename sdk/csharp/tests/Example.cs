using System.Threading.Tasks;
using Ruya;

// Not a MonoBehaviour or a Node: call Load, Save, AskForRom, Update and TryAgain from yours.
public class Example
{
    Saves saves;
    RuyaResult loaded = RuyaResult.Invalid; // Load was not called
    RomAsk ask;
    Rom rom; // kept in a field while the core uses its path
    public bool DriveAway; // show a button "Try again"
    public string Playing;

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

    // Before the program ends, when the core has unloaded. It waits for a save still under way.
    public void Close()
    {
        rom?.Dispose();
        ask?.Dispose();
        saves?.Dispose();
    }
}
