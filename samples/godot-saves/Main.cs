// SPDX-License-Identifier: CC0-1.0
// Counts the presses of the Confirm button and keeps the count in a save slot (sdk/csharp/Ruya.cs).
using System;
using System.Runtime.InteropServices;
using Godot;
using Ruya;

public partial class Main : Control
{
    Saves saves;
    Label label;
    int count;
    bool maySave; // only after the save was read, or when there is none
    bool saving;
    int asked; // the count in the last write asked for
    PosixSignalRegistration stop; // kept in a field: a dropped one stops listening

    public override void _Ready()
    {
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
        asked = count;
        Report(maySave ? "" : $"Not saving: {result}");
        // Close app sends SIGTERM, which would end the game at once, with no _ExitTree: quit by ourselves.
        stop = PosixSignalRegistration.Create(PosixSignal.SIGTERM, signal =>
        {
            signal.Cancel = true;
            Callable.From(() => GetTree().Quit()).CallDeferred(); // on the main thread
        });
    }

    public override async void _UnhandledInput(InputEvent input)
    {
        // Godot's ui_accept may have no pad button of its own.
        if (!input.IsActionPressed("ui_accept") && !(input is InputEventJoypadButton { ButtonIndex: JoyButton.A, Pressed: true }))
            return;
        count++;
        Report("");
        if (!maySave || saving)
            return; // the loop below writes this press too
        saving = true;
        var result = RuyaResult.Ok;
        while (result == RuyaResult.Ok && asked != count) // one write at a time
        {
            asked = count;
            result = await saves.WriteAsync(Slot(), BitConverter.GetBytes(asked)); // no frame waits for the disk
            if (!GodotObject.IsInstanceValid(this) || !IsInsideTree())
                return;
        }
        saving = false;
        if (result != RuyaResult.Ok)
            Report($"Not saved: {result}");
    }

    SaveInfo Slot() => new SaveInfo { Slot = "slot1", Title = "Presses", Progress = $"{count} presses" };

    // On the way out, also after Close app: the presses made during the last write, then wait for both.
    public override void _ExitTree()
    {
        if (maySave && asked != count)
            saves.Write(Slot(), BitConverter.GetBytes(count));
        saves?.Dispose();
        stop?.Dispose();
    }

    void Report(string note)
    {
        label.Text = $"Presses: {count}\n{note}";
    }
}
