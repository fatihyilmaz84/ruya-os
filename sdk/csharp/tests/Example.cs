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
