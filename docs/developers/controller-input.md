# Controller input and the Guide button

A console game is played with a controller from the sofa. This chapter says what your game receives (one virtual pad per player, while your game is in front: an Xbox 360 pad, or one like the player's own controller), what the console keeps for itself (the Guide button), and what is not finished (see "What is built"). The input code in the sample game works on any Linux desktop as well.

*Checked against the code as of 2026-11-13; what works for a profile game and in the VM as of 2026-12-27; players and `ruya-input` as of 2026-12-29; the virtual Switch Pro as of 2026-12-30. Items marked **planned** are not built yet.*

## The rules

1. **Use SDL's gamepad API** (or the engine's, which wraps it): it knows hundreds of controllers, gives you the same button names for all of them (`SOUTH` is A on an Xbox pad and Cross on a PlayStation pad) and tells you when a pad is plugged in or unplugged.
2. **Support hot-plug.** The player turns a controller on after the game started, and a Bluetooth pad sleeps and reconnects. Open a pad when it is added, close it when it is removed, never assume pad 0 exists.
3. **A controller must be enough.** Menus, dialogs and the first start included. Keyboard and mouse are a fallback; do not assume a keyboard is attached ([Full screen and lifecycle](fullscreen-and-lifecycle.md) has the menu rules).
4. **Never use the Guide button** (the logo button in the middle: Xbox, PlayStation, Home). It belongs to the console: it opens Ruya Hub, which freezes your game ([Full screen and lifecycle](fullscreen-and-lifecycle.md)). Do not bind it, do not show "press Guide" hints.
5. **Use a dead zone** (about 20 %) on sticks, and let the D-pad do the same job as the left stick in menus.
6. **When a controller is connected, ignore the keyboard for gameplay.** Outside your game (the Hub over it, a desktop with a key-mapping tool) the same pad also types arrow keys and Enter; reading both moves a player twice. Keep keyboard and mouse for when there is no pad.
7. **Do not quit on Esc or Back.** On the console the B button also arrives as the Esc key. Leaving a game is the Guide's job; handle `SDL_EVENT_QUIT` and `SIGTERM` ([Full screen and lifecycle](fullscreen-and-lifecycle.md)).

## Example: SDL 3

An emulator maps the pad to its machine's own keys the same way: [`samples/chip8`](../../samples/chip8/README.md) turns the D-pad, the left stick, the face buttons, the shoulders, the triggers and the stick clicks into CHIP-8's 16 keys (`pad_keys` in `src/main.c`, the table in its README), and reads the keyboard only when no pad is connected.

Open and close pads as they come and go (from `samples/hello-game/src/main.c`):

```c
/* sample: samples/hello-game/src/main.c */
            case SDL_EVENT_GAMEPAD_ADDED: /* hot-plug: a pad appears at any time */
                if (!pad) {
                    pad = SDL_OpenGamepad(e.gdevice.which);
                    printf("hello-game: controller connected: %s\n", pad ? SDL_GetGamepadName(pad) : "?");
                }
                break;
            case SDL_EVENT_GAMEPAD_REMOVED:
                if (pad && SDL_GetGamepadID(pad) == e.gdevice.which) {
                    SDL_CloseGamepad(pad);
                    pad = NULL;
                    printf("hello-game: controller removed\n");
                }
                break;
            case SDL_EVENT_GAMEPAD_BUTTON_DOWN:
                if (e.gbutton.button == SDL_GAMEPAD_BUTTON_SOUTH) { /* A / Cross */
```

Read the sticks and the D-pad each frame, and fall back to the keyboard only when there is no pad:

```c
/* sample: samples/hello-game/src/main.c */
        if (!pad) { /* with a controller, ignore the keys (rule 6): outside the game the pad also types arrow keys */
            if (keys[SDL_SCANCODE_LEFT] || keys[SDL_SCANCODE_A]) dx -= 1;
        } else {
            dx += deadzone((float)SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTX) / 32767.0f);
            dy += deadzone((float)SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY) / 32767.0f);
            if (SDL_GetGamepadButton(pad, SDL_GAMEPAD_BUTTON_DPAD_LEFT)) dx -= 1;
```

SDL already includes mappings for common controllers. For one it does not know, add a mapping line (SDL's `SDL_GAMECONTROLLERCONFIG` format: GUID, name, then `button:source` pairs). An example line (an Xbox 360 pad on Linux; take real lines from SDL's `gamecontrollerdb.txt`):

```sh
export SDL_GAMECONTROLLERCONFIG='030000005e0400008e02000014010000,Xbox 360 Controller,a:b0,b:b1,back:b6,dpdown:h0.4,dpleft:h0.8,dpright:h0.2,dpup:h0.1,guide:b8,leftshoulder:b4,leftstick:b9,lefttrigger:a2,leftx:a0,lefty:a1,rightshoulder:b5,rightstick:b10,righttrigger:a5,rightx:a3,righty:a4,start:b7,x:b2,y:b3,platform:Linux,'
```

In a Flatpak set it with `--env=SDL_GAMECONTROLLERCONFIG=...` in `finish-args`, or call `SDL_AddGamepadMapping` from code. Unity, Godot, Unreal and SDL-based engines have the same idea in their own input settings.

## More than one player: which player is it? *(experimental, RUY-2299)*

**For one player SDL is enough**: open the first one that is added (on RuyaOS that is player 1's when your game starts). It is also enough when it does not matter who is who. SDL tells you when a controller appears and goes, names its buttons and rumbles.

What SDL cannot tell you is **which player holds it**. The console numbers its players 1 to 4 and shows that number in the Hub. SDL's index and player index only follow the order in which controllers appeared, so without help the console's player 2 can be player 1 in your game. One call of the SDK gives you the number:

```c
#include "ruya-input.h"   /* compile ruya-input.c with your game */

/* in SDL_EVENT_GAMEPAD_ADDED, after pad = SDL_OpenGamepad(e.gdevice.which) */
int seat = ruya_input_seat(SDL_GetGamepadPath(pad));   /* 1 to 4; 0: not known */
```

Check for 0 before you use it as an index: `players[seat - 1]` breaks on a PC. With SDL 2 (2.24 or later) pass `SDL_GameControllerPath(controller)`. A C# game (Unity, Godot) calls `Pads.Seat(path)` of `Ruya.cs` ([Engines](engines.md)).

Copy [`ruya-input.h` and `ruya-input.c`](../../sdk/README.md) into your game, or link `libruya`. It is experimental: your game carries its own copy, so a later version of the console or the SDK cannot change it.

- **Call it once**, right after you opened the controller, and keep the answer: a controller keeps its seat until it is removed. The call opens the device for a moment (usually 5 to 10 ms in a virtual machine, sometimes more), so not every frame.
- **0 is a normal answer**: a PC, a Windows build (also under Proton or Wine on RuyaOS), a controller that has just gone. Then take the first free place, as you would without the library. Do not hide the controller, and do not show an error.
- **Keep a player's place** when their controller is removed, and give it back to the controller with the same seat. With 0 you cannot know whose controller came back: it takes the first place without a controller, also a kept one.
- **A seat is a label, not a person and not proof.** Any program of the player can make a controller that says "player 1", so two controllers can say the same seat: let the player who has the place keep it. Do not use the seat for saves, names or rights.
- **No "press A to join".** On RuyaOS a controller that appears is a player who joined, and one that is removed is a player who left ([when that happens](#what-your-game-sees-a-virtual-pad-of-its-own)).
- **"Controller away" is only visible for a removed controller.** On RuyaOS one that ran flat stays in your game and is silent, and SDL cannot tell you so. The console can: `away` in [Who is playing](players.md#quick-start) *(experimental, RUY-2362)*, which also has each player's colour and tells you when another person has a seat. The sample below asks it.

[`samples/two-players`](../../samples/two-players/README.md) does all of it, for one to four players:

```c
/* sample: samples/two-players/src/main.c */
/* The place for a controller: its seat, or the first one that no controller has. */
static struct player *place_for(int seat)
{
    if (seat >= 1 && seat <= PLAYERS && !players[seat - 1].pad)
        return &players[seat - 1];
    for (int i = 0; i < PLAYERS; i++)
        if (!players[i].pad)
            return &players[i];
    return NULL;
}
```

**The names of the buttons** come from SDL: `SDL_GetGamepadButtonLabel` says A for the bottom button of the Xbox pad, Cross for a DualSense's and B for a Switch Pro's, and the sample shows that. They **can be wrong when the player remapped the controller**: you get the button they chose, already remapped ([The player's controls](#the-players-controls-what-your-game-sees-is-already-remapped)), so "Press A" may be another button in their hand. Names and pictures that follow the remap are **planned** (RUY-418). Until then show SDL's name, and let the player find the action in your own controls screen too.

**An engine** that gives you the device's path can use the same call; Godot does not give it ([what to do](engines.md#which-seat-has-a-pad-in-godot)), and Unity is not checked. The path has to be the event node (`/dev/input/event<n>`), which is what SDL gives in a sandbox of RuyaOS. For a `/dev/hidraw<n>`, which SDL can give on a PC, the answer is 0.

**Without controllers at hand**, on a Linux PC: `sudo python3 sdk/tools/test-pads.py` connects two Xbox 360 pads, and you plug, unplug, press and move them by typing (`help` lists the commands). With `--seats` they also say player 1 and 2, as on RuyaOS. It cannot make a DualSense or a Switch Pro.

## Xbox 360 wireless receiver

The Xbox 360 Wireless Gaming Receiver for Windows (Microsoft's, or a clone with the same USB ids) works with the in-kernel `xpad` driver (the image installs Fedora's `kernel-modules-extra` for it): nothing for you or the player to install, no firmware. The player pairs a pad with the sync button on the receiver and then the one on the controller; the console only explains this on its "no controller" screens. Your game sees each pad as an ordinary "Xbox 360 Controller" (one device per pad, up to four; the d-pad may be reported as four buttons), which SDL already maps, and pads come and go while the receiver stays plugged in. Nothing about the receiver reaches you. Not tested on real hardware yet (planned: the Dell). The Xbox One/Series Wireless Adapter is a different device and is not supported.

## What the console does with the same controllers

`ruya-inputd` is a small service that reads every gamepad and re-emits **navigation as keyboard keys** on a virtual keyboard, so that the shell (which only understands keys) can be driven by a pad. Your game never opens the physical pads (it has no access to them); it gets a virtual pad of its own (next section). The mapping, used while the console's own screens are in front:

| Pad | Key the shell receives |
|---|---|
| D-pad, left stick | arrow keys |
| A (south) | Enter |
| B (east) | Esc |
| Start | Menu |
| LB / RB | Page Up / Page Down |
| Guide (Mode) | the `HomePage` key, which the shell takes |

What this means for a game:

- **While your game is in front the pads type no keys** (only Guide, which goes to the console): the press arrives once, on your virtual pad.
- **B is Esc on the console's screens**, not in your game; still, do not quit on Esc (rule 7: a keyboard has one).
- **The Guide key never reaches you**, neither as a key nor as a pad button. The shell's `KeyRouter` takes it while your game is in front (by default your game is frozen from the press on, and Ruya Hub opens when the button is let go; it gets nothing while Guide is down or the Hub is open and receives input again when it closes).
- **This holds for every connected controller, and for a long press** *(experimental, RUY-11)*. Any pad's Guide button is the console's: letting it go after a short press opens or closes Ruya Hub, holding it for 0.8 seconds opens the console's power card (Sleep, Restart, Turn off, Switch profile) *(RUY-2117)*. While Guide is down no other button of the pad reaches your game; the release of a key that was down before does. Neither mouse clicks and motion nor any finger on a touch screen reaches it either, but a button or finger already down before Guide still sends its motion and release to your game *(RUY-2171)*. The same is true of the mouse and touch while Ruya Hub or the power card is open over your game *(RUY-2171, RUY-2117)*. Neither the press, the hold nor the release is sent to your virtual pads (`BTN_MODE` is declared on them so SDL's mapping applies, but it is never pressed), whichever pad it came from and whatever the player's controller profile says. **You cannot rebind, intercept or time it**, and a controller profile cannot map another button onto it. Do not wait for a Guide event to pause: the Hub freezes you (unless the player turned that off), it does not ask. Your game gets neither a Guide event nor any warning: under the Hub, frozen or not, your pads stay and are held in neutral (see "The pad comes and goes" below); only Home, the lock, a profile switch or the end of your game removes them. *VM check pending: `vm-input-check.sh guide`.*

## What your game sees: a virtual pad of its own

The console's input service (`ruya-inputd`, since RUY-3) makes the pads below, and the shell tells it which app is in front on every change (RUY-409: the route `app` while your game has the screen, `overlay` under the Hub or a system dialog, `locked` at the profile picker, `shell` at Home). Built, tested on the development machine against a mock service and run in a virtual machine (`scripts/vm-input-check.sh shell`, RUY-430, image 0.0.71); the real-pad test on hardware (SuperTuxKart with a DualSense) is still to come, so treat the timings below as targets.

- **One virtual pad per player who joined**, while your game is in front: an Xbox 360 wired pad as far as your game can tell, unless it gets pads like the players' own (next point) *(experimental, built RUY-121, VM check pending: `vm-input-check.sh players`)*. Pad *n* is player *n*, and pad 1 is the player who signed in. A controller that has not joined is not a player and **is not seen by your game** *(experimental, RUY-122)*: a new controller joins through the console's "Who's playing?" prompt, which opens when it connects or presses a button (your game is frozen meanwhile, see [Full screen and lifecycle](fullscreen-and-lifecycle.md)). **Do not build your own join flow** ("press A to join"): a controller that has not joined never reaches you, so such a screen would wait for nothing. A player who joins reaches you as a **new pad** `ruya-input/pad<n>` appearing while you run (hotplug), and a player who leaves through the Hub as that pad's **removal**; a controller that drops removes nothing while your game runs (below, *experimental, RUY-681*). If the player chooses **Not now**, that controller stays invisible to your game, and its button presses ask no more while this instance of your game runs; unplugging it and plugging it in again, or pressing its Guide button, asks again. The right design is a controller screen that follows hotplug: list the pads that are there and react when one appears or is removed (a removal is a player who left through the Hub, or the end of your run; a controller that drops is only silence, below). **Current limit** *(experimental, until RUY-628)*: a profile with a PIN, or one that is already playing, cannot join through the prompt yet. A player who leaves through the Hub is a removed pad; a dropped controller is not (its pad only goes silent). **The player key is the `phys` name, not the index** ([`ruya_input_seat`](#more-than-one-player-which-player-is-it-experimental-ruy-2299) reads it for you): `ruya-input/pad<n>` stays player *n* for the session (a DualSense has it in its `uniq`, next point). **Pad *n* is a seat, not a person** *(experimental, RUY-681)*: after a quiet phase another player may carry it, and your game gets no signal when that happens. Treat a pad as a controller slot (what your game binds to a player's car or character), not as a person's identity: do not keep per-person data (names, saves, unlocks) keyed on pad *n*. SDL's device index and instance id follow the order in which pads were made. **Player 1 is created first** *(experimental, built RUY-540, VM check pending)*: when your game comes to the front, every joined player's pad is made at once *(experimental, RUY-681, VM check pending: `vm-input-check.sh coop`)*, by player number: the pad that signed the profile in first (`ruya-input/pad1`, the lowest event node, SDL index 0, so a game that opens one pad gets it). Your game can open the others only once it can open player 1's pad, or after 2 s if the console could not confirm that *(experimental, RUY-541, VM check pending)*. SDL index 0 is pad 1 only for pads made together like this: a player who joins while your game is in front is added at once, as a new device with the next SDL index and the lowest player number your game has no pad for; a player whose pad is still there, quiet, from earlier in this run gets that pad back (below). Numbers can have gaps (player 2 left, player 3 stays pad 3), and live pads are never renumbered. **A player who moves to another controller** keeps the same pad *(experimental, RUY-627)*, unless the new controller needs another kind of pad (next point): the same device, node and SDL instance id, now fed by the other controller; a button the player holds on it as they move waits until it is let go. If the player signed in with the keyboard, there is no pad 1 until they pick a controller. Name `Ruya Xbox 360 Pad`, USB, vendor `045e`, product `028e`, version `0114`; the buttons A, B, X, Y, LB, RB, Back, Start, the Guide button (declared, never pressed), the two stick clicks; both sticks (-32768..32767), both triggers (0..255), the D-pad as a hat. SDL picks its built-in "Xbox 360 Controller" mapping for it, so you do not need a mapping line. Buttons follow their **position**: whatever the player holds (a DualSense, a Switch pad), the bottom button is A. Who sits in which seat, and in which colour, is in [Who is playing](players.md) *(experimental)*.
- **A pad like the player's own** *(experimental, RUY-2303, checks in the VM and on hardware pending)*. For a PlayStation controller your game can get a DualSense (`054c:0ce6`) instead of the Xbox 360 pad, so it can show the matching buttons ([which controller your game sees](#which-controller-your-game-sees-experimental)). Which kind your game gets is decided when it starts and stays so while it runs; only when a player goes on with a controller that needs another kind (there are three: Xbox 360 pad, DualSense, Switch Pro) is their pad replaced: a removal, then a new pad with the same player number. When the console cannot make the DualSense or the Switch Pro in time, the player gets the Xbox 360 pad for that run: go by the pad you find, not by the kind you expect. That DualSense also carries the player's motion sensors and touchpad (two fingers and the click) *(experimental, RUY-2332)*: each is an evdev node of its own beside the pad's, as the kernel's PlayStation driver makes them, and SDL's sensor calls read the motion. All three nodes are there and open to your game when it starts. Tell them apart by what they can do (`EVIOCGBIT`, `EVIOCGPROP`), not by udev: your sandbox has no `/run/udev`. **The player of a DualSense is in its `uniq`, not its `phys`** *(experimental, RUY-2339, checked in the VM: `vm-input-check.sh match`)*: the kernel's driver leaves `phys` empty, and `uniq` (`EVIOCGUNIQ`) reads `02:52:<player>:<three more parts>` on all three nodes, two hexadecimal digits a part, so `02:52:01:...` is player 1. The last three parts are not stable: do not store or compare them. SDL 3 has no call for either name (on Linux its joystick serial comes from udev, not from `uniq`): `ruya_input_seat` opens the event node that `SDL_GetJoystickPath` gives and asks it *(RUY-2299, checked in a sandbox in the VM: `vm-input-check.sh seat`)*. The Xbox 360 pad is the other way round: its `phys` names the player and it has no `uniq`. SDL does not show you the touchpad until RUY-2306. While an overlay is open the sensors say that the pad lies flat and still and that no finger is on it, and a finger that was down when your game comes back is not reported until it is lifted. The battery always reads full: it is not the player's.
  - **For a Nintendo controller it can be a Switch Pro** (`057e:2009`) *(experimental, RUY-2304, checks in the VM and on hardware pending)*, by the same rules: [the virtual Switch Pro](#the-virtual-switch-pro-experimental).
- **Only your game's profile can open it.** The node gets one access entry, for the Unix user of the profile your game runs as; another profile's game and the shell are refused. The physical pads stay closed to every game.
- **A controller that drops stays as an idle pad for up to 60 s and comes back as the same pad** *(experimental, RUY-627, VM check pending: `vm-input-check.sh seathold`)*. When a player's controller turns off, sleeps or runs flat, your pad is **not** removed: it stays, the same device and node, with one neutral frame (sticks centred, nothing pressed) and then nothing (a Switch Pro's motion node goes on, [see there](#the-virtual-switch-pro-experimental)); rumble you play meanwhile is dropped, while effects you upload are kept. If that controller (or, for a serial-less USB pad plugged into another socket, the one like it) comes back within 60 s, the same pad carries its input again and your uploaded rumble effects work on it; you see no removal and no addition. After 60 s without it the player's seat ends, but **the pad stays, quiet, until your game ends** *(experimental, RUY-681, VM check pending: `vm-input-check.sh coop`)*: a game that does not survive a pad removed and made again (SuperTuxKart) keeps every pad it saw. When player 1's controller drops, the Hub opens over your game and pauses it *(experimental, RUY-38, VM check pending)*, which you see as any overlay; a dropping controller of players 2 to 4 pauses nothing. Your game is paused only when the Hub opens and when a controller that has not joined asks "Who's playing?" (below); a seated player's own play never pauses it. In detail:
  - **Rumble.** The effect ids you uploaded stay valid across the hold, the quiet phase after it and the return: do not upload them again. Plays are dropped while the pad is held or quiet. An effect playing when the controller dropped, or when the pad is taken over by another controller, is stopped and does not resume: send a new play. The exception is a Switch Pro: an effect that has not ended by then goes on by itself when the pad's input is back. If uploading your effects to the returning controller fails, that effect is lost (the console only logs it); a play of it then does nothing.
  - **You cannot tell a held pad from an idle one.** There is no event and no flag: one neutral frame is written when the controller drops, and its return sends no event either (the motion events of a Switch Pro come in both cases and say nothing about it), so whatever your game keeps of the pad's buttons and sticks is only as fresh as the last event you read.
  - **The same pad, maybe another controller.** After the return (also to another controller, a like USB pad or a player who moved), the pad keeps its player number (the `phys` of an Xbox 360 pad or a Switch Pro, a DualSense's `uniq`), its event node and its capabilities. The one exception *(experimental, RUY-2339)*: in a game that gets pads like the players' own (above), a controller that needs another kind of pad brings a new one. You see the old pad removed and a new pad added, with the same player number and its own node and capabilities.
  - **After 60 s** the pad still stays, quiet, while your game runs *(experimental, RUY-681)*. When the player joins again ("Who's playing?"), the same pad carries their input again; player 1's own controller coming back later carries it again with no prompt (pad 1, RUY-1547); a new player takes a player number your game has no pad for, and takes a quiet pad over only when every free number has one. The pad is removed when your game ends, the console locks or the profile switches, or the player leaves through the Hub.
  - **Off the console** your game sees no virtual pad, so nothing of this can be reproduced there; the shell's input mock models the seats only, not the quiet pads after the hold (`Input.mockRemoveDevice(id)`, then `Input.mockAddDevice({id: ...})` within the hold, or player 1's after it; `Input.mockSeatHoldMs(ms)` shortens it). To test your side, stop feeding your game input from a pad for a while without closing it: it must cope with no event at all.
- **The pad comes and goes**: it is destroyed when the player locks the console, switches profile, ends your game (after it has exited), or goes to another game, and a new one is made when your game is in front again. **Your own windows do not count as going away** *(experimental, RUY-814)*: the pad survives focus moving between the windows of your game (a launcher and the game it starts, a settings window), and when the last window closes while your game still runs it stays for up to 3 seconds (`windowGapMs`), so a game that closes one window and maps the next keeps the same pad. The 3 seconds end early when the next window appears, when your game exits, or when the player opens the Hub or goes Home on purpose; then the pad goes as above. Going Home while your game waits frozen, and any stop of your game while it has its pad (Close app from the Hub or a card's Options menu, Force quit, the console powering off or restarting), do **not** remove it before your game exits *(experimental, RUY-611, RUY-1238, VM checks pending: `vm-input-check.sh close`, `vm-input-check.sh shutdown`)*: a game that saves its controller choice on quit (LibreQuake wrote `joy_device -1` after seeing its pad removed) finds the pad it had. The pad stays held in neutral meanwhile (no input reaches your game, so nothing can be pressed to confirm a save), for at most as long as the stop takes (about 30 seconds, then your game is killed; Force quit and powering off included), and it goes at once if the player locks the console or switches profile meanwhile. A game that a profile switch froze is thawed for a power off with no pad. When your game has exited the pad is destroyed, so a read that fails with `ENODEV` after your own exit is normal. A game that is not frozen when the player goes Home loses its pad then, as before. On a removal your open descriptor reads `ENODEV` and SDL reports the pad as removed: rule 2 (hot-plug) is what keeps your game working. The new pad is a new device to SDL: its instance id (`SDL_JoystickID`) and its player index are new each time, so never cache them, a device path or a node name across a removal; keep your own per-player state and give it to whichever pad is added next. Ruya Hub does **not** remove it, also when it freezes your game *(experimental, RUY-541, VM check pending: `vm-input-check.sh shell`)*: after the Hub you read the same pad, with nothing but one neutral frame (sticks centred, nothing pressed) queued from the time you were frozen; on a Switch Pro's motion node a `SYN_DROPPED` and the last tenth of a second at rest.
- **How soon it is back.** Under an overlay, whether it leaves your game running or freezes it, the pad stays (held in neutral) and nothing comes or goes. After Home with a game that was not frozen, the lock or a profile switch, the new pad is made the moment your game is in front again and can be opened as soon as the console has set its access entry, typically well under a second (measured in the VM, `scripts/vm-input-check.sh`); SDL's hot-plug sees it then.
- **While an overlay is open** over your game (Ruya Hub, a system dialog), the pad is held in neutral: sticks centred, nothing pressed, written once when the overlay opens and then nothing until your game is back in front. A Switch Pro's motion node is not silent meanwhile: it goes on saying that the pad lies flat and still ([more](#the-virtual-switch-pro-experimental)). When your game is back in front, a button the player still holds (the A that closed the Hub) does not reach you until it is let go.
- **Guide never reaches you**, and while your game is in front the pads produce **no keyboard keys** any more (only Guide, for the shell): the double input of the table above ends.
- **No legacy joystick API.** There are no `/dev/input/js*` nodes on RuyaOS (the `joydev` module is never loaded: those nodes would be readable by every user). Read pads through evdev, as SDL, Wine and Proton do.
- **Without `--device=input` (or `all`) there is no pad at all** on another system: the sandbox then has no `/dev/input`. On RuyaOS the console adds `--device=input` to every app it starts *(experimental, RUY-837, VM check pending: `vm-input-check.sh startpad`)*, because many games are packaged without it; still ask for it in your manifest (see "Flatpak permission" below), so your game works everywhere and the Store tells the player it uses controllers. The grant shows you only your own player pads: every other node in `/dev/input` stays closed to your user.
- **Your pad is there before your first frame** *(experimental, RUY-837, VM check pending: `vm-input-check.sh startpad`)*: the console makes the player pads, and sets their access, before it starts your game (it waits at most a second for that), so a game that looks for controllers only once at start-up finds them. Rule 2 (hot-plug) still matters: a pad can come and go later (below).
- **Two variables are set for every app the console starts** *(experimental, RUY-2338, VM check pending: `vm-play-check.sh launch-windows`)*, so a pad behaves the same whichever kind it is. `PROTON_DISABLE_HIDRAW=1`: Proton reads the pad through its event node, because no app can open a hidraw node. `SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0`: SDL 2 names buttons by position, `SDL_CONTROLLER_BUTTON_A` is always the bottom one (as `SDL_GAMEPAD_BUTTON_SOUTH` is in SDL 3). A value that your app's own Flatpak manifest sets (`--env` in `finish-args`) wins over the console's, so do not set them there.
- **Rumble**: the basic left and right motors (`FF_RUMBLE`), forwarded to the physical pad while your game is in front, when that pad can rumble. An overlay stops what plays. On the Xbox 360 pad and the DualSense it stays off until you play again (SDL does that every two seconds for a rumble that lasts); on a Switch Pro an effect that has not ended by then goes on by itself when your game is back in front. So give an effect the length you mean (`replay.length`) instead of one that you stop by hand: it then ends in time while your game is frozen too. Gyro, touchpad, lights and adaptive triggers are not there on the Xbox 360 pad (T-373).
- **Devices your app makes itself** *(experimental, RUY-1063, VM check pending: `vm-input-check.sh uinput`)*. While your player's profile is signed in, its apps may open `/dev/uinput` (they need `--device=all` to see it; Steam Input makes its own virtual pad this way). A device you make reaches nobody else: the console's shell and its input service never read it, and its node opens only for your profile's apps, only while your profile is signed in (not at all if it appeared within 2 seconds of a profile switch). After the console locks or switches profile, `/dev/uinput` no longer opens for you. A keyboard or mouse you make reaches no game window yet (planned, RUY-1090). The `phys` name you give it means nothing to the console: a device named `ruya-input/pad1` is the console's player pad only when the console made it.

## Which controller your game sees *(experimental)*

A player with a PlayStation controller can get a virtual DualSense instead of the Xbox 360 pad, and one with a Nintendo controller a virtual Switch Pro, so a game that knows it shows the right buttons. Each player has one pad in your game, never two.

For each game the console asks, in this order, and takes the first answer:

1. **The player**, per game and per profile: if they picked "Match my controller" or "Xbox", that is what your game gets, whatever your package says. "Automatic" (the default) goes on to step 2.
2. **Your package**: `controller_pads` in the `play.json` of a `.play` ([Play packages](play-packages.md)), `match` or `xbox`. The validator refuses any other word. A Flatpak has no such key.
3. **The kind of game**: a Linux game (a Flatpak whose categories have `Game`, a `.play` of the runner `native` or `engine`) gets `match`; a `.play` for Wine or Proton, an emulator (a Flatpak whose categories have both `Game` and `Emulator`, an app with `x-ruya-systems`, a `.play` of the runner `emulator`) and a launcher of Windows games get `xbox`.

Apps that are not games, games started through Steam and the console's own apps have no such choice: they see Xbox 360 pads.

- **Leave `controller_pads` out** when the rule by kind is right, which it is for a game on SDL's gamepad API: `SDL_GAMEPAD_BUTTON_SOUTH` is the bottom button on all of these pads; only the label differs. `samples/hello-play-native` writes `match` only to show the key.
- **Write `xbox`** when your Linux game knows Xbox pads only: it reads raw evdev numbers, or shows only Xbox buttons.
- **Write `match`** for a Windows game that you tested through Wine or Proton with a DualSense and a Switch Pro: players of both kinds of controller get theirs. It reads the pad through XInput as before: the makers' own reports (on a DualSense touchpad, trigger effects, often the PlayStation button pictures) do not reach it yet.
- **`match` is a wish.** A controller the console has no matching pad for is an Xbox 360 pad to your game too, and so is any controller when the console cannot make its matching pad in time for your start. Support the Xbox 360 pad always.
- The key grants nothing: no device, no permission.

The player finds the choice on your game's options page, "Controller in this game" (an emulator's or a launcher's page says "Controller in its games": its one choice counts for everything it runs). A change counts from the next start of your game. Built and tested on the development machine (RUY-2303, RUY-2339, RUY-2340); the checks in the VM and on hardware are pending.

## The virtual Switch Pro *(experimental)*

*(RUY-2304. Built and tested on the development machine; the checks in the VM (RUY-2305) and on hardware are pending. What is said of SDL was read in the source of SDL 3.4.14, the version in the runtime of `.play` games, `org.freedesktop.Platform//26.08`; it was not run with this pad.)*

**Who gets one.** A player with a Nintendo controller, in a game that gets pads like the players' own: a Switch Pro, Joy-Cons (a pair, or a single one), a Wii U Pro, a Wii Remote, and the Nintendo 64 and Super Nintendo controllers. A controller with analog triggers (GameCube) is an Xbox 360 pad to your game. The virtual pad always declares everything a Switch Pro has: what the player's own controller lacks stays at rest, and you cannot see that it is missing. A Wii U Pro has no motion sensors, a Super Nintendo controller no right stick (one without any stick moves the left one with its D-pad). So let every action be reached without motion and without rumble.

**Its nodes.** Two: the pad, and its motion sensors. No touchpad. The player is in the `phys` of both, as for the Xbox 360 pad, and `ruya_input_seat` knows it.

**Buttons go by place.** With raw evdev codes, mind the left and the top button: they are the other way round than on the Xbox 360 pad. A DualSense has them as the Switch Pro does.

| Place | On a Switch Pro | Its code | Code on the Xbox 360 pad |
|---|---|---|---|
| bottom | B | `BTN_SOUTH` | `BTN_SOUTH` (A) |
| right | A | `BTN_EAST` | `BTN_EAST` (B) |
| left | Y | `BTN_WEST` (`0x134`) | `BTN_X` (`0x133`) |
| top | X | `BTN_NORTH` (`0x133`) | `BTN_Y` (`0x134`) |
| shoulders | L, R | `BTN_TL`, `BTN_TR` | the same |
| triggers | ZL, ZR | `BTN_TL2`, `BTN_TR2` | the axes `ABS_Z`, `ABS_RZ` |

The D-pad is a hat, minus and plus are `BTN_SELECT` and `BTN_START`, and the stick clicks are where they are on the Xbox 360 pad. Home and Capture are declared and never pressed.

**ZL and ZR are on or off**, and on as soon as the player's trigger is pulled at all. SDL still has them as trigger axes: they read 0 or 32767, nothing between. Do not make an action depend on how far a trigger is pulled.

**SDL** gives the buttons by place: `SDL_GAMEPAD_BUTTON_SOUTH` is the bottom button, and its label is B.

**Motion.** On the evdev node `ABS_X`, `ABS_Y`, `ABS_Z` are the acceleration and `ABS_RX`, `ABS_RY`, `ABS_RZ` the turn rate, with the time in `MSC_TIMESTAMP` (microseconds). Take the units from each axis' resolution (`EVIOCGABS`): 4096 to one g and 14247 to one degree a second here, 8192 and 1024 on a DualSense. The axes lie as Nintendo's driver has them, so a pad that lies flat has one g on z, and on y on a DualSense. SDL turns them into its own directions, the same for both pads, with gravity on its y axis (to be checked with a real pad, RUY-2521).

**The motion node is never silent.** As long as the pad exists it gives three frames about every 15 ms: also under an overlay, while the player's controller is gone, and when that controller has no sensors. All these say that the pad lies flat and still. So:

- Motion events are no sign that a player is there or holds the pad.
- If you have the node open and do not read it, for instance while the Hub freezes your game, its queue runs over after about a tenth of a second. The next read then starts with `SYN_DROPPED`: drop everything up to the next `SYN_REPORT` and ask for the state with `EVIOCGABS`. SDL does this for you.

**Rumble is approximate.** The strong and the weak motor each have about a hundred steps on this pad, closer together when weak, and the console turns them into levels for the player's own controller. Do not tell the player anything by a fine difference in strength.

**Battery.** The battery always reads full: it is not the player's. SDL reads no battery of these pads, neither here nor for a DualSense.

**Do not rely on** the device name, the numbers in its `uniq`, the exact strength of a rumble, or the pad being there because the player owns a Nintendo controller: when it cannot be made in time they get the Xbox 360 pad.

## The player's controls: what your game sees is already remapped

> **Experimental.** The behaviour and the file format below are public ([tier C](api-surface.md#tier-c-data-only-formats), ADR-022) but may change without notice until the first release. Built in the service (RUY-42) and tested on the development machine; the run in the VM is pending (`scripts/vm-input-check.sh`), and the player edits these settings in Settings > Controllers > Controls in games (RUY-465).

The player can change their controls for all games at once: a Nintendo button layout, any button moved to another, and per stick a dead zone, a response curve, a sensitivity and inverted axes. The console applies this **before** your game reads the virtual pad, so you receive the player's choice and must not undo it:

- **The sticks arrive with a dead zone already applied** (by default 8 % in the middle and 2 % at the edge, round, rescaled so that the full range still reaches ±32767). Keep your own dead zone small (rule 5's 20 % is for pads that reach you raw); on RuyaOS a resting stick reads exactly 0.
- **A button may not be where its label is.** With the Nintendo layout the bottom button (A on your Xbox-style pad) is what the player presses on the right. Show button hints by function and position ("A"), as rule 1 says; never print a physical label you guessed from the controller's name.
- **Guide is never remapped onto your pad**, and the console's own screens keep their buttons whatever the player set for games.
- **Changes apply at once**, also while your game is running: a pad's state can change between two frames without the player touching it (a button the player holds is released and the new one pressed). It can also happen by itself in the first moments after the player signed in or joined: the pad has the default controls until the player's own have been read *(RUY-2480)*. Treat it like any other input change.

**Controls for one game** *(built: the service, RUY-2452, the console naming the game that runs, also a ROM, RUY-2453, and the page where the player sets them, RUY-2454; VM check pending)*. The player can change the controls of your game alone, on its options page, "Buttons and sticks". For each button and each stick setting the console then takes the first of these that sets it: the player's controls for your game, those for the app that runs it (an emulator or a launcher; a ROM is a game of its own), those for all games, the default. Every player with a profile has their own. A guest gets the first player's controls for your game and the app that runs it, except those made for one particular controller. Your game cannot read any of this and is not told when it changes, and a package cannot bring controls of its own. When a game is removed from the console, every player's controls for it go too *(VM check pending: `vm-input-check.sh profiles`)*; a game that still runs keeps them until it ends.

**The profile format** is the one the console stores and will export to a USB drive, so a player can keep and share their controls: JSON, `schema_version` 1, described by [`docs/specs/schemas/input-profile-v1.json`](../specs/schemas/input-profile-v1.json) (the design is `06-input.md` section 7). A profile lists only what it changes, may state a layout (`inherits`: `default`, every face button by its position, or `nintendo`, south and east and west and north swapped; never another file), may be limited to one controller family or one controller (`match`), and holds data only: nothing in it is ever run. Each controller is mapped by its own profile *(built RUY-545, VM check pending)*: the player's profile for that controller, else for its family, else for all controllers, so two virtual pads in your game can map the same button differently. A profile without `match` is the one for all controllers. The console checks every file on load, save and import, refuses unknown fields and says why in `path: message` lines; it also refuses what a schema cannot express: more than 64 KiB, macro waits over 10 s in all, a macro step without its target or `ms`, a macro inside a macro, a `button` or `axis` target that is not one of the pad's, inner and outer dead zones that leave nothing between them, an `inherits` that is not one of the console's layouts (when the file is saved), an `id` starting with `controls-` on a profile that is not global (below), and names with control or text-direction characters. What the console applies today: buttons and sticks to buttons, sticks, triggers or nothing (with `invert`, `scale` and `threshold`), the stick settings and `trigger_threshold`. Keys, mouse, layers, chords, macros, turbo and the other modes, motion and `smoothing` are stored and checked but not applied yet (planned: T-372, T-373); the input then keeps its default.

This file is also `samples/controller-profile-example/profile.json`, and the console's checks run on it (`services/ruya-inputd/tests/profile_schema.rs`):

```json
{
  "schema_version": 1,
  "id": "my-controls",
  "name": "My controls",
  "description": "Nintendo layout, jump on L1, a softer left stick, the right stick's up and down inverted.",
  "scope": { "type": "global" },
  "inherits": "nintendo",
  "match": { "family": "playstation" },
  "mappings": [
    { "from": "l1", "to": { "type": "button", "code": "south" } },
    { "from": "right_y", "to": { "type": "axis", "code": "right_y", "invert": true } }
  ],
  "settings": {
    "left_stick": { "inner_deadzone": 0.12, "curve": "precise" },
    "trigger_threshold": 0.1
  }
}
```

`scope.type` is `global` (all games) or `game`, whose `game_id` is the console's id of the game (`flatpak:<app id>`, `rom:<entry id>`). In a file `scope` and `match` are hints: the console puts an import where the player started it. There is no `output` any more: a file that has one is refused, since which controller your game sees is chosen [as above](#which-controller-your-game-sees-experimental). A profile for one game that states no layout keeps the player's own, and a file leaves to the player's other controls whatever it does not list; so an export *(planned, RUY-688)* will list every input.

**Stick maths** (06-input.md section 7): with `r` the stick's distance from the centre (0..1), `r' = clamp((r - inner_deadzone) / (1 - inner_deadzone - outer_deadzone), 0, 1)`; the curve gives `c` = `r'` (linear), `r'²` (precise) or `√r'` (aggressive); the output is 0 when `r'` is 0, else `anti_deadzone + (1 - anti_deadzone) · c`, times `sensitivity`, at most 1, in the stick's own direction; `invert_x` and `invert_y` flip an axis afterwards. A trigger uses `trigger_threshold` as its dead zone.

**Reserved ids:** an `id` starting with `controls-` names the console's own global slots, so only a profile with `scope.type` `global` may use it; the console refuses any other scope with such an id (`/id: the "controls-" prefix is reserved for global profiles`), so an imported file can never replace a controller's own profile. A stored file that breaks the rule is skipped at load with a journal line and left on disk unchanged. A plain schema validator does not catch this rule.

**To check a file off the console:** any JSON Schema 2020-12 validator with the schema above covers everything but the extra rules; `ruya-inputd --session` (on a Linux desktop) answers `org.ruyaos.Input1.ValidateProfile` on the session bus with the console's own verdict. Games do not read or write these files; the console's settings do.

## What is built, and what is not

**Verified in the VM** (T-130, `scripts/vm-app-check.sh` with `vm-key-client.qml`): a Wayland client full screen in the shell receives keyboard events (letters from the keyboard), and the Guide key (Super, or the pad's `HomePage`) opens the overlay over the client instead of reaching it.

**Built, checked in the VM:** pad access for a game running as a profile. The physical pads stay closed to profile users (the device rules, `70-ruya-input.rules`, spec 01 section 2.1, give only the shell's session and `ruya-input` an access entry); the virtual pad of the section above is the way in. The service half is checked in the VM with a test pad (`scripts/vm-input-check.sh check`); the shell's half (who is in front) is tested on the host against the mock service (`shell/tests/tst_input_route.qml`), and in the VM (`vm-input-check.sh shell`: the test app in front gets a virtual pad and Lock takes it away; passed, RUY-430, image 0.0.71). The part that checks that the Hub's pause keeps the same pad was added after that run (RUY-541); the hardware race is pending.

**Conformance (ADR-022):** the virtual pad is the public raw surface; `scripts/vm-input-check.sh` is its conformance test. `vm-input-probe.py check` opens the pad of a game with Xbox 360 pads as the game's profile user and checks its name `Ruya Xbox 360 Pad`, id `0003:045e:028e:0114`, keys, axes and rumble, that another profile's user and the shell are refused, that Lock makes an open descriptor read `ENODEV`, and that no `js*` node exists; `vm-input-check.sh match` checks the DualSense instead *(experimental)*: that it is the player's only pad, its `uniq`, and its motion and touch (the Switch Pro has only the tests on the development machine until RUY-2305); `vm-input-check.sh shell` checks that the shell's route makes the pad when your game is in front, keeps the same pad (event node) under the Hub's pause with no `destroyed` in the journal (RUY-541), and removes it at Lock.

**Not built or not proven:**
- **The whole path on real hardware** (your window in front, the virtual pad, the Hub's pause): the default, `shell` and `fallback` modes of `vm-input-check.sh` ran in a virtual machine (RUY-430, image 0.0.71); what this page marks VM check pending did not, and the hardware run is pending.
- **Steam Input.** Steam reads the virtual Xbox-style pads and may make its own virtual pad for the game (above, *experimental, RUY-1063*: hardware check pending, one Steam pad and one player in Half-Life). Its own ownership mode (06-input.md section 5.3) and the check that nothing is handled twice are **planned**.
- Rumble, gyro, touchpad, LEDs, battery of a pad from inside a game: not tested. The console shows each pad's battery itself (spec 03 section 2.1).
- Player assignment *(experimental, built RUY-540 and RUY-121, VM check pending)*: the pad that signed the profile in is "player 1" for that profile (spec 03) and is the game's `ruya-input/pad1`; the other players are the pads that joined, `ruya-input/pad<n>` for player *n*. Read the player number with [`ruya_input_seat`](#more-than-one-player-which-player-is-it-experimental-ruy-2299), not from the SDL index: the index is 0 for pad 1 only when the pads were made together (your game came to the front), and a pad made later (a join, a move, a reconnect) gets the next index. Choosing who joins happens in the console's "Who's playing?" prompt *(experimental, RUY-122)*; a controller that did not join never reaches your game. Every player's pad belongs to your game's user: you cannot tell which profile a player is, and their input is just another pad to you. If a player's controller is unplugged while your game is in front, their pad stays for 60 s and is the same pad when the controller comes back *(experimental, RUY-627)*; after that it goes away and does not come back by itself.

**Flatpak permission:** ask for `--device=input` (Flatpak 1.18, the version in Fedora 44, lists `input` among the devices in `flatpak-build-finish(1)`; older Flatpaks only know `--device=all`). The Store shows it as "Uses game controllers". `--device=all` is shown as "High risk" and Standard profiles need an admin PIN to install it; do not use it for pads ([Permissions](permissions-and-sandbox.md)).

## Checklist

- [ ] Pads are opened on `SDL_EVENT_GAMEPAD_ADDED` and closed on `..._REMOVED`; the game starts and plays with no pad and with a pad plugged in later.
- [ ] Everything, menus included, can be done with a controller (A accept, B back, D-pad move).
- [ ] The Guide button is not bound anywhere.
- [ ] With a pad connected, keyboard input does not also move or act.
- [ ] Esc and B do not quit the game.
- [ ] Stick dead zone, and the D-pad works like the left stick in menus.
- [ ] With several players: each has the place of the console's player number (`ruya_input_seat`), and the game also works when it answers 0.
- [ ] No hint text names a keyboard key when a pad is in use (show "A", not "Enter").

## Sources

Checked on 2026-11-13 against: `man flatpak-build-finish` (Flatpak 1.18.4); `services/ruya-inputd/src/mapping.rs` (the key map), `routing.rs` (routes, virtual pads, rumble, the profile applied), `pad.rs` (the virtual pad's identity, keys and axes), `profile.rs`, `engine.rs` and `book.rs` (the profile format, the stick maths, the built-in profiles), `tests/profile_schema.rs`; `image/rootfs/usr/lib/udev/rules.d/70-ruya-input.rules` and `74-ruya-input-acl.rules`, `image/rootfs/usr/lib/modprobe.d/ruya-no-joydev.conf`; `scripts/vm-input-check.sh` and `vm-input-probe.py` (what a profile user can open and read); `docs/specs/06-input.md` sections 1, 3, 5; `services/ruya-profiles/src/accounts.rs` (`useradd` with no extra groups); `shell/src/input/KeyRouter.h`, `shell/qml/InputRoute.qml` and `shell/src/input/Input.cpp` (the route the shell sends), `shell/tests/tst_input_route.qml`; `docs/specs/00-overview.md` ADR-003; `docs/specs/01-platform.md` section 2.1; `docs/specs/03-services-and-apps.md` sections 2.1, 5; `services/ruya-store/src/appstream.rs` (`--device=input` is "gamepad", `all` is "all-devices"); `scripts/vm-app-check.sh`; `docs/STATUS.md` (B-006); the sample's input code, built against SDL 3.4 in the freedesktop 26.08 runtime and exercised headless (hot-plug and the pad paths were not run: no pad in the test environment). On 2026-12-29, for the section on more than one player: `sdk/ruya-input.c`, `samples/two-players` and its test, and `scripts/vm-input-check.sh seat` in a virtual machine (SDL 3.4.18 and SDL 2 in a Flatpak sandbox, both kinds of pad, then the sample). On 2026-12-30, for the virtual Switch Pro: `services/ruya-inputd/src/switchpro.rs`, `matched.rs`, `dualsense.rs` and `routing.rs`, and the source of SDL 3.4.14 (`SDL_sysjoystick.c`, `SDL_gamepad.c`, `SDL_gamepad_db.h`), not run with this pad.
