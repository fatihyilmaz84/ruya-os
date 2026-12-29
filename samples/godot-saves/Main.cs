// SPDX-License-Identifier: CC0-1.0
// Counts the presses of the Confirm button and keeps the count in a save slot (sdk/csharp/Ruya.cs).
using System;
using System.Threading.Tasks;
using Godot;
using Ruya;

public partial class Main : Control
{
    Saves saves;
    Label label;
    int count;
    bool maySave; // only after the save was read, or when there is none
    bool saving;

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
        Report(maySave ? "" : $"Not saving: {result}");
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
        int written;
        RuyaResult result;
        do
        {
            written = count;
            var data = BitConverter.GetBytes(written);
            var info = new SaveInfo { Slot = "slot1", Title = "Presses", Progress = $"{written} presses" };
            result = await Task.Run(() => saves.Write(info, data)); // a write waits for the disk
        } while (result == RuyaResult.Ok && written != count);
        saving = false;
        Report(result == RuyaResult.Ok ? "" : $"Not saved: {result}");
    }

    void Report(string note)
    {
        label.Text = $"Presses: {count}\n{note}";
    }
}
