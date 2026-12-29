// SPDX-License-Identifier: CC0-1.0
// Counts the presses of the Confirm button and keeps the count in a save slot; shows the slots and the seats of the
// controllers, and leaves when the console closes it (sdk/csharp/Ruya.cs).
using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Godot;
using Ruya;

public partial class Main : Control
{
    Saves saves;
    Label label;
    string slots = "", seats = "", note = "";
    int count;
    bool maySave; // only after the save was read, or when there is none
    bool saving;
    int written; // the count that is on the disk
    readonly Lifecycle life = new Lifecycle();
    Task leaving; // the console closes us, and the last writes are under way or done

    public override void _Ready()
    {
        // Close app also sends a SIGTERM, which would end the game at once, with no _ExitTree.
        var signal = Lifecycle.CatchSigterm();
        if (signal != RuyaResult.Ok)
            GD.Print($"A SIGTERM will not be told: {signal}"); // NotOnRuyaOS without libruya.so
        ProcessMode = ProcessModeEnum.Always; // _Process also while a game has paused its tree
        label = GetNode<Label>("Label");
        var result = Saves.Open(null, out saves);
        if (result == RuyaResult.Ok)
        {
            result = saves.Read(SaveKind.Save, "slot1", out var data);
            if (result == RuyaResult.Ok && data.Length == 4)
                count = BitConverter.ToInt32(data, 0);
            else if (result == RuyaResult.Ok)
                result = RuyaResult.Damaged; // not our bytes: leave them
        }
        // NotFound from Open means no data folder: saves is null then.
        maySave = saves != null && (result == RuyaResult.Ok || result == RuyaResult.NotFound);
        written = count;
        ListSlots();
        FindSeats();
        Input.JoyConnectionChanged += PadsChanged;
        // Library.Problem says why libruya.so is not there; a game for players would not show it.
        note = maySave ? "" : $"Not saving: {result} {Library.Problem}";
        ShowState();
    }

    public override void _Process(double delta)
    {
        life.Update();
        if (life.Stopping && leaving == null)
        {
            // The presses made during the last write, or after one that failed. Not when the save was not loaded.
            if (maySave && written != count)
                _ = saves.WriteAsync(Slot(), BitConverter.GetBytes(count));
            leaving = life.Saved(saves); // it waits for the writes, no frame does
        }
        if (leaving != null && leaving.IsCompleted)
            GetTree().Quit();
    }

    public override async void _UnhandledInput(InputEvent input)
    {
        if (leaving != null)
            return; // nothing is written after Saved
        // Godot's ui_accept may have no pad button of its own.
        if (!input.IsActionPressed("ui_accept") && !(input is InputEventJoypadButton { ButtonIndex: JoyButton.A, Pressed: true }))
            return;
        count++;
        ShowState();
        if (!maySave || saving)
            return; // the loop below writes this press too
        saving = true;
        var result = RuyaResult.Ok;
        while (result == RuyaResult.Ok && written != count && leaving == null) // one write at a time
        {
            int asked = count;
            result = await saves.WriteAsync(Slot(), BitConverter.GetBytes(asked)); // no frame waits for the disk
            if (result == RuyaResult.Ok)
                written = asked;
            if (!GodotObject.IsInstanceValid(this) || !IsInsideTree())
                return;
        }
        saving = false;
        if (result == RuyaResult.Ok)
            ListSlots();
        note = result == RuyaResult.Ok ? "" : $"Not saved: {result}"; // stays until a write succeeds
        ShowState();
    }

    void ListSlots()
    {
        if (saves != null && saves.List(SaveKind.Save, out var list) == RuyaResult.Ok)
            slots = string.Join("\n", list.Select(slot => $"{slot.Slot}: {slot.Title}, {slot.Progress}"));
    }

    // Godot does not say which device file a pad is, so this asks for every one. It finds which seats have a
    // controller, not which Godot device has which seat. It opens each file, so call it at the start and when a pad
    // comes or goes, not every frame.
    void FindSeats()
    {
        var found = Directory.Exists("/dev/input")
            ? Directory.GetFiles("/dev/input", "event*").Select(Pads.Seat).Where(seat => seat != 0).Distinct().OrderBy(seat => seat)
            : Enumerable.Empty<int>();
        seats = string.Join(", ", found.Select(seat => $"player {seat}"));
    }

    void PadsChanged(long device, bool connected)
    {
        FindSeats();
        ShowState();
    }

    SaveInfo Slot() => new SaveInfo { Slot = "slot1", Title = "Presses", Progress = $"{count} presses" };

    // When the window closes: the presses made during the last write, then wait for both. After Close app _Process has done
    // it already, and the game may end before this has run (docs/developers/engines.md).
    public override void _ExitTree()
    {
        Input.JoyConnectionChanged -= PadsChanged;
        if (leaving == null && maySave && written != count)
            saves.Write(Slot(), BitConverter.GetBytes(count));
        saves?.Dispose();
        GD.Print($"Closed at {count} presses");
    }

    void ShowState()
    {
        label.Text = $"Presses: {count}\n{slots}\nControllers: {seats}\n{note}";
        GD.Print(label.Text.Replace('\n', '|')); // the console's journal has it
    }
}
