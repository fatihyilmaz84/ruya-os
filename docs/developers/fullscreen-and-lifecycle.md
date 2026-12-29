# Full screen and lifecycle

How your game is started, what the screen looks like to it, how it is stopped, and how to build screens that read from the sofa. The short version: **you get the whole screen, you do not choose the size, you stop when asked, you can be frozen at any moment (the Guide button's Hub pauses you), and the player's way back is the Guide button, not yours.**

*Checked against the code as of 2026-11-11; the lifecycle events section as of 2026-11-23 (RUY-1098; its sample, RUY-158); GPU buffers and how pads reach a game as of 2026-12-27. Items marked **planned** are not built yet.*

## How your game is started

The shell asks the session service (`org.ruyaos.Session1`, `Launch(app_id, profile)`). `ruya-session` runs, as the root-owned service it is, one command that starts your app **as the profile's own Unix user** in that user's systemd manager:

```sh
systemd-run --user --wait --collect --property=Type=notify --property=NotifyAccess=main \
    --property=TimeoutStartSec=90 --property=KillMode=mixed \
    --machine=ruya-p3@.host --unit=ruya-app-ruya-p3-org.example.Game.service \
    -- /usr/bin/ruya-session app-run org.example.Game
```

`ruya-session app-run`, a small console process in that unit, runs `flatpak run --system --device=input --instance-id-fd=3 org.example.Game` and waits for it. Your game counts as started once Flatpak has made its sandbox's instance (the console learns the instance id from Flatpak, not from your game); if Flatpak has not got that far within 90 seconds, the launch fails. Your game sees nothing of this: no extra argument, no `NOTIFY_SOCKET`, the same sandbox *(RUY-1481; the VM check is pending)*.

So:

- Your game runs as `ruya-p<N>`, never as root and never as the shell's user, inside the Flatpak sandbox, in the unit `ruya-app-ruya-p<N>-<app-id>.service` (the sandbox itself is in `app-flatpak-<app-id>-<n>.scope`).
- It is started as `flatpak run <app-id>` **with no arguments**. Anything you need to configure goes in your config file, not on a command line.
- There is **one instance per profile and app**: starting a game that is already running for that profile is refused (`already-running`).
- Each profile has its own data ([Saves and data](saves-and-data.md)).
- **Display (T-164, *experimental*).** Your game should use the Flatpak permission `--socket=wayland`. Inside the sandbox you see `WAYLAND_DISPLAY=wayland-0`, a socket only your profile can open, and `SDL_VIDEODRIVER=wayland` is set for SDL games. Your window is shown only while your profile is signed in; when the console is locked or another profile signs in it is hidden, and your game is frozen until your profile signs in again (see "Suspend, profile switch and sleep" below). The console gives apps GPU buffers through `linux-dmabuf` (ask for `--device=dri`). Pads reach the game as virtual gamepad devices, not through the window ([Controller input](controller-input.md)). A game that cannot open a window should exit with an error (the sample does) rather than hang.
- **X11-only games (ADR-034, *experimental*; measured once on the test machine through a prototype, RUY-1; the VM check is pending, RUY-436).** X11 mode applies only when your `sockets` list `x11` or `fallback-x11` and not `wayland`; a game that lists both stays on Wayland. Such a game still runs: the console starts a private X server (Xwayland through xwayland-satellite) for that one instance and stops it when the game ends. Your game sees `DISPLAY=:99`, its own cookie in `XAUTHORITY=/run/flatpak/Xauthority`, `SDL_VIDEODRIVER=x11` and `XDG_SESSION_TYPE=x11`, and no `WAYLAND_DISPLAY`. The X screen is the full display, your window is shown full screen like a Wayland one, and the Hub, the pause and Close work the same. Pads reach an X11 game the same way as a Wayland one (the virtual pad, through evdev). No other app, not even another of the same profile, can reach that X server. Relative pointer motion (mouse-look, pointer lock) may not work until RUY-437. Prefer Wayland: X11 is a compatibility layer, not a second display path.

## Full screen is not optional

Your game is a Wayland client (xdg-shell; through Xwayland for X11-only games). The console's compositor is the shell itself, and for every toplevel window it sends the **fullscreen** state with the size of the output and puts the window in the shell's app layer. So:

- Do not try to be windowed, maximise, set a size or position yourself, or open extra top-level windows.
- Draw at whatever size you are told. The display is a TV: 1280x720, 1920x1080 or 3840x2160. Render at a fixed logical size and let the toolkit scale (SDL: `SDL_SetRenderLogicalPresentation`), or lay out relative to the window, and handle a resize. Picking the resolution and refresh rate in Settings is **planned** (T-198); the game follows whatever mode the output has.
- Do not draw your own close or home button. The shell draws nothing over a running game except Ruya Hub (which pauses it, next section), the volume indicator, urgent notices (with the player's "Don't interrupt games" setting on, the default, only critical ones: an update restart about to happen, the console overheating, the battery of the only controller running low, and the answer to something the player just chose in the shell; a small card in the top right corner inside the safe area that takes no input and no focus; the rest waits in the notification centre, RUY-413) and, only when the player switches it on in Ruya Hub > Performance, the performance overlay, only over a game (an app, such as a media player or a manager, never gets it: the shell asks the Library whether what is in front is a game; RUY-1856): small blocks of numbers (FPS, frame time, CPU, GPU, memory, temperatures, power) in both top corners inside the safe area. The overlay takes no input and no focus; your game keeps every key. (Built, T-469.) An app that asked the player something through the ROM door (*experimental*: the access card for a ROM request, RUY-1738, and the confirm card of a ROM manager's delete, RUY-1736; see [ROM games](roms.md)) gets that card over itself, only while it is in front: it is **not frozen** and keeps running and drawing behind the card, but it gets no controller input until the card closes.

## The Guide button and Ruya Hub: your game is paused

The Guide button (Super on a keyboard) is taken by the shell before your game sees it. A short press opens **Ruya Hub**, the shell's control panel, over your game, when the button is let go. **Your game is frozen from the press until the Hub closes** *(experimental, RUY-2116; before, from the moment the Hub opened)*, also when its window first appears under the open Hub: the console does not ask you to pause, it stops your processes. (ADR-033 point 3, owner decision 2026-11-10; built in T-457; hardware check pending.) Holding Guide for 0.8 seconds opens the console's **power card** (Sleep, Restart, Turn off, Switch profile) over your game, which stays frozen under it as under the Hub and runs again when the card closes *(experimental, RUY-2117)*. The press, the hold and the release of any pad's Guide button belong to the console and never reach your game, as a key or as a pad button, and a game cannot rebind or intercept them; once a profile is signed in only player 1's Guide opens the Hub, and another controller's Guide asks the console for something else (who plays) instead *(experimental, RUY-11, RUY-38; tests: `routing.rs` `guide_reaches_the_shell_from_any_pad_before_a_sign_in_...` and `tst_hub_controllers.qml`; VM check pending: `vm-input-check.sh guide`)*. **The Hub also opens when player 1's controller drops** while your game is in front (it turns off, sleeps, runs flat or is unplugged), which pauses your game exactly as Guide does; when that controller is back the player resumes from the Hub as always *(experimental, RUY-38; VM check pending)*. Players 2 to 4 losing their controller pause nothing. The game gets neither a Guide event nor any warning; its pads stay under the Hub, frozen or not, held in neutral, and it reads the same pads after the Hub *(experimental, RUY-541)*: see "The pad comes and goes" in [Controller input](controller-input.md).

**One case runs on: your last window closes while the Hub is open** *(experimental, RUY-2285)*, such as a setup window, or a splash that goes before the main window. The same holds under the power card and the "Who's playing?" screen. With no window the player could not resume you, so the console thaws you: you run, with sound and without input, and you are frozen again when your next window appears. So you can get several short freezes while the Hub stays open, and a `Resume` each time you run again ([Lifecycle events](#lifecycle-events-experimental)). To avoid this, open the next window before you close the last one.

### What the player sees

- Your **last frame stays on screen** under the Hub, and your **sound stops**. The Hub's header names the game, shows its running time and, once the console knows the game is frozen, says "Paused". No key or pad button reaches your game while the Hub is open.
- **Resume** (focused when the Hub opens), **B** or **Guide** again close the Hub and thaw the game, which gets the keyboard focus back at once.
- **Home** leaves the game **frozen** behind Home. It shows as "Running" on Home and in the Hub, and it stays frozen, for minutes or hours, until the player brings it back with Play on its card or "Switch to" in the Hub. Hold on to that: a game is not only paused for the seconds a menu is open.
- **Switch to** another running game thaws that game and leaves yours frozen. *(Experimental, RUY-2035; planned for apps, none can post a notification yet.)* An action of an app's notification that the player picks, in the Hub or on the notifications page, does the same: the app that posted it comes to the front, thawed, or is started when it does not run. It gets the action once its window is in front, not before; if the start fails it gets nothing and the notification stays. When another app starts this way over your game, your game stays frozen, as behind Home, also when that start fails.
- **You are also frozen while the console asks a new player who is playing** *(experimental, RUY-122)*: a controller with no player that connects or presses a button opens "Who's playing?" over your game, which freezes you exactly as the Hub does (the same setting applies) and shows "Paused" with your game's name. You stay frozen **as long as the prompt is open, with no timeout**; when two controllers ask one after the other you stay frozen through both. It closes when the new player picks a profile and joins, chooses "Not now", presses B or Guide, when the asking controller is unplugged, and when no profile may play any more (a Lock or a profile switch). Then you are thawed and get the focus back by yourself, unless the Hub was already open under the prompt (or opens as it closes because player 1's controller dropped meanwhile): then you stay frozen until the Hub closes. A player who joins reaches you as a new pad (see [Controller input](controller-input.md)). If they choose "Switch", the console changes profile and your game stays frozen and kept, as with any profile switch. With "Pause games when Ruya Hub opens" off you are not frozen: you keep running while the prompt is open but see no input (your pads are held in neutral, no key reaches you), and nothing changes for you when it closes. **The same after a sleep** *(experimental, RUY-707)*: when the console wakes from sleep with a profile signed in (not while it is locked or on the profile picker) and player 1's controller is not connected, "Who's playing?" opens over your game at once (or within about 10 s, when that controller drops just after the wake) and freezes you the same way: your last frame stays, your **sound stops**, no input reaches you, with no timeout. It shows the signed-in player first. **A continues only on the signed-in player's card; B and Guide continue from any card; A on another card switches profile.** When the player continues you are thawed and get the focus back, under the Hub rules above. If a controller answered, it is player 1's controller from then on and your pad 1 carries its input: the same pad if you still have it from before the sleep, otherwise a new pad appears while you run (hot-plug, see [What your game sees](controller-input.md#what-your-game-sees-a-virtual-pad-of-its-own)). With the keyboard alone no controller is player 1's, so your pad 1, if you have one, stays quiet until a controller joins. If the player switches profile, you stay frozen and kept under the previous profile and are thawed when that profile signs in again. A wake while player 1's controller is still connected changes nothing for you.
- **Not frozen, but without input** *(experimental, RUY-2297)*: when the drive a game of yours was opened from is pulled out, a card of the console is over your app until the player answers it ([Games on a drive](roms.md#games-on-a-drive)).
- **Close app** thaws your game, then stops it (see [Stopping](#stopping-quit-crashed-killed)); the player sees "Closing <name>..." until it has ended.
- **Not frozen:** the player can turn the setting **"Pause games when Ruya Hub opens"** off (Settings, System; on by default; meant for online games). If the console fails to freeze the game (the service refuses or does not answer in time), the Hub opens anyway and nothing is shown as paused. In both cases your game keeps running under the Hub, sees no input, and is never told. **Write for both**: frozen is the normal case, running without input is the other.
- The game **in front** is the one frozen: any game the console started for the signed-in profile, including SDL and pygame games whose window the shell cannot match to a running app (T-467).
- Time under the Hub does not count as play time ([What the console records](play-time.md)).

### What your game experiences while it is frozen

The freeze is the Linux cgroup freezer (`systemctl freeze` on the game's unit and on every active Flatpak scope of the app, so both scopes of an Electron app are frozen). It is **not** `SIGSTOP`: no signal arrives and there is no handler to run. Your threads simply do not get the CPU. The table says what that means; "measured" is explained below the table.

| Aspect | What happens | Basis |
|---|---|---|
| Code | Nothing runs: no thread, no timer callback, no signal handler, no frame. The process cannot save, answer or draw. | measured |
| The clocks | `CLOCK_MONOTONIC`, `CLOCK_REALTIME` and `CLOCK_BOOTTIME` keep running: after 6 s frozen all three had advanced 6.085 s between two loop iterations. The CPU-time clock (`CLOCK_PROCESS_CPUTIME_ID`, `clock()`) did not move. SDL's tick counter and Qt's `QElapsedTimer` are monotonic: they jump too. | measured |
| Timers | They expire while you are frozen and fire late, once you run. A `timerfd` with a 1 s period reported 6 expirations in its first read after the thaw (one read, count 6); a `select` or `sleep` returns when you run, not when it was due. | measured |
| Sockets | They stay open and keep their queued data. After the thaw you read everything that arrived, at once (6 pings in one read). The peer sees silence: a peer with a 3 s timeout would have dropped you (in the test it only noted that, and the game was answered normally afterwards). A real server, a NAT or a Wi-Fi access point may drop the connection sooner or later, **so treat every network connection as lost after a pause** and expect a reset or end-of-file on your first read. | measured on loopback; the rest is how TCP and servers behave |
| Signals | A signal sent to a frozen process is delivered when it runs again. The console never relies on that: **Close app thaws first** and then sends `SIGTERM`. | measured |
| Window | The connection to the compositor stays open and the compositor keeps showing your last committed frame. You commit nothing while frozen. | the compositor code |
| Sound | Your PulseAudio stream is not fed. The console also **parks your playback stream** (T-466): it moves it to a silent null sink, so the sound card has nothing to play and goes idle, and moves it back where it was when you are thawed (back to the console's default output, or to the output it had been moved to). Your stream stays open; you see no error, no disconnect and no event. After **5 s** with no sound from you, the sound server **pauses your stream** (it stops reading it, so its read position stops) and resumes it at your next write; at the thaw you are asked for at most about 5 s of sound, however long the freeze (RUY-425: before, a stream with `prebuf` 0, such as OpenAL-soft's, was asked for the whole freeze's worth at once, and a game aborted inside libpulse after almost 2 hours). The same pause applies to any stream of yours that underruns for 5 s while you run; the 5 s are a tuning value that may change. A stream is parked only while no other game of the same profile runs, so a game that plays is never silenced by a frozen one. The console thaws you first and moves the stream back right after, so the sound you write in the first moment after the thaw (until the stream is back, expected well under a second) goes to the null sink and is not heard; there is no burst of old sound. Your code does nothing. While a game is parked, a null sink `ruya-parked` can appear in the sink list: do not enumerate, select or rely on it; its name and existence are not an API. Do not move your stream by hand. Not yet heard on hardware. | the code (`ruya-devices` `park.rs`; the pause: `pulse.idle.timeout` in `ruya-profile-pulse.conf`); VM check pending, not yet heard on hardware |
| Memory | When you have been frozen for **30 seconds** and the console has swap (the image has compressed zram swap since T-465), the console asks the kernel to move about half of your memory out to it (`memory.reclaim`, T-466; "about half" and the 30 seconds are tuning values that may change); the kernel takes the pages you used least recently. Nothing is lost and you are not told: the pages come back when you touch them, so the first frames after a long pause can take a little longer (the lead's study on the test machine: the thaw of a racing game of about 1 GB took about 0.2 s and 42 MB came back within 0.4 s). Never at the moment the Hub opens, and not without swap. The console cannot tell whether the Hub is still open over you, so 30 seconds under the Hub count too. The kernel stops what takes more than 90 % of the RAM or more than 8192 tasks: the limit is one for all of your profile's apps together, on the profile's `app.slice` (RUY-855, RUY-1376; at the limit it ends the largest process there, usually the game, possibly the Steam client). | the code (`ruya-session` `session.rs`, `RECLAIM_AFTER`); study (lead); VM check pending |
| Files | Nothing happens to open files. A write in flight is not completed by anyone, so your data on disk is whatever you had flushed. | how the freezer works |

*Measured:* a stand-in game (a Python 3 program in a transient systemd user service, fed by a TCP peer outside it) was frozen with `systemctl --user freeze` for 6 s and thawed, on Fedora 44 under WSL, systemd 259, on 2026-11-11. It is not a Flatpak and not a Wayland client, so the Wayland rows are not in it. The freeze call took 0.5 s that run (the machine was busy building an image); the thaw call took 7 ms.

**How long the freeze and the thaw take.** The Hub opens at once and then asks the session service to freeze you: the freeze lands a moment later (in the test above 0.5 s, and the service gives up on each step after 5 s, an internal limit that may change), so your game can run for a few frames under the open Hub before it stops. The thaw is quick (7 ms in the test above; about 200 ms for a large game on the test machine). A key the player presses in that moment waits in your Wayland connection until you run (expected from how sockets work; not checked on the console).

### What your game is told

**Nothing you can rely on.** The compositor's Wayland code sends your window the fullscreen state and a size when it is created, and never the `activated` or `suspended` `xdg_toplevel` states or any other state change ([spec 03 section 4.6](../specs/03-services-and-apps.md) plans them; do not use them). When the Hub opens the shell moves the keyboard focus from your window to the Hub. Whether your toolkit then reports a focus loss to you (`SDL_EVENT_WINDOW_FOCUS_LOST`, Qt's `applicationStateChanged`, Godot's `NOTIFICATION_APPLICATION_FOCUS_OUT`) has **not been checked on the console yet**: it may arrive just before the freeze, or not at all; and if it is sent while you are frozen you receive it after the thaw, in order, with the focus coming back right behind it. After the thaw you get no "resumed" call unless you registered for the experimental [Lifecycle events](#lifecycle-events-experimental) (then `Resume`, with how long you were frozen). What you can always see is the **gap**: your loop ran, and the monotonic clock says several seconds, minutes or hours have passed.

### What to do

1. **Detect the pause from the clock, not only from an event.** A registered app gets `Resume(frozen_ms)` after the pause ([Lifecycle events](#lifecycle-events-experimental)); keep the clock as the fallback, since an app that did not register, a console without the service and a failed call give no event. Measure the time between iterations of your main loop. A gap longer than about a second (a frame is never that long) means the console had you frozen (or suspended). Handle it in one place.
2. **Clamp the time step.** Use `min(gap, 0.1 s)` for simulation and physics so nothing teleports and no timer fast-forwards. The sample does this (`dt`), and with it the player's play time in the game does not grow while the game is frozen.
3. **Do not resume gameplay by itself after a long gap.** Pause your own game on the gap (a pause menu, the way every console game does) and let the player press a button to continue. Do the same on a focus-loss event **if** your toolkit sends one: that is also the only signal you get when the setting is off or the freeze failed, where you keep running with no input under the Hub.
4. **Re-check the clocks your game keeps.** Cooldowns, timeouts, "daily" resets and cut-scene timers that compare against the monotonic clock all see the gap. Wall-clock time (`CLOCK_REALTIME`) also advanced, as it does on any pause. A video or audio stream that follows a clock should seek or restart, not fast-forward to catch up.
5. **Treat network connections as dropped.** Online games: after a gap, check the connection, reconnect and re-sync with the server before play continues; keep any "you were disconnected" screen short. Do not hold a lock or a lobby slot on the server that needs your replies in time. Offline games need nothing.
6. **Save at safe points.** A frozen game cannot react to anything. Close app does thaw it first and gives it the time of [Stopping](#stopping-quit-crashed-killed) (a registered app is told `Stopping` and gets up to 5 seconds before the `SIGTERM`; then up to 30 seconds, less if the player chooses Force quit), but a power cut, the out-of-memory killer or a crash while you are frozen give you no chance. Write the player's progress at checkpoints ([Saves and data](saves-and-data.md)) instead of counting on being told.
7. **Do not try to refuse or prevent the pause.** There is no call to say "do not freeze me" (the player's setting is the only switch), and the Hub is the player's way out.

```python
import time

MAX_STEP = 0.1       # the longest time step the simulation takes, in seconds
PAUSED_GAP = 1.0     # a gap this long means the console had us frozen

last = time.monotonic()     # set this again just before your main loop, so loading is not taken for a pause

def frame_step():
    global last
    now = time.monotonic()
    gap, last = now - last, now
    if gap > PAUSED_GAP:
        on_resumed(gap)          # your function: pause menu, check the connection, re-sync clocks
    return min(gap, MAX_STEP)
```

**Test it:** on a RuyaOS dev machine, as root, freeze and thaw your running game the way the Hub does ([Testing and debugging](testing-and-debugging.md)). Lifecycle events for apps are an experimental API ([Lifecycle events](#lifecycle-events-experimental)): there is no notice before a freeze, and a registered app learns of one afterwards, from `Resume`.

## Stopping: quit, crashed, killed

### Quick start: save when you are closed

`ruya-lifecycle` (C, CC0, *experimental*) tells your game with one call per frame that the console closes it, so that it can save, and that it was paused. Copy `ruya-lifecycle.c`, `ruya-lifecycle.h`, `ruya-bus.c` and `ruya-bus.h` from [`sdk/`](../../sdk/README.md) into your game and compile them with it (`-pthread`; there is nothing to link, it loads libsystemd by itself), or link `libruya`. The program below also needs `ruya-saves.c` and `ruya-saves.h`. Your game carries the library; the console does not provide it (ADR-072). A Windows build gets nothing from it, also when it runs in Wine on the console: there, save while the game is played. In C# it is the class `Lifecycle` of [`Ruya.cs`](engines.md#the-calls).

**Your game must ask to be told.** A `.play` package: [`"permissions": { "platform": ["lifecycle"] }`](play-packages.md#asking-to-be-told-when-you-are-paused-or-closed). A Flatpak: `--system-talk-name=org.ruyaos.Platform1` in its manifest. Without it only the `SIGTERM` tells your game.

This is a whole program ([`sdk/examples/lifecycle.c`](../../sdk/examples/lifecycle.c)); it saves with [`ruya-saves`](saves-and-data.md#save-slots-with-ruya-saves-experimental):

```c
/* sample: sdk/examples/lifecycle.c (whole) */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "ruya-lifecycle.h"
#include "ruya-saves.h"

static ruya_saves *saves;
static int may_save;
static int played; /* the game: frames */

static void load_game(void)
{
    void *data = NULL;
    size_t len = 0;
    int r = ruya_saves_open(NULL, NULL, &saves);
    if (r >= 0)
        r = ruya_saves_read(saves, RUYA_SAVE, "slot1", &data, &len);
    if (r >= 0 && len == sizeof played)
        played = *(int *)data;
    free(data);
    may_save = r >= 0 || r == -ENOENT; /* after another error there may be a save that you did not load: ask the player */
    printf("example: %d frames played before\n", played);
}

static void save_game(void) /* it returns when the save is on the disk */
{
    const ruya_save_info info = {.slot = "slot1", .title = "A quiet place", .autosave = 1};
    if (saves && may_save && ruya_saves_write(saves, &info, &played, sizeof played) >= 0)
        printf("example: saved %d frames\n", played);
    else
        printf("example: not saved\n");
}

int main(void)
{
    const struct timespec frame = {.tv_nsec = 16000000};
    ruya_lifecycle life = {0};
    uint32_t seen = 0;
    int quit = 0;

    setvbuf(stdout, NULL, _IOLBF, 0);
    /* Two ways to hear of a stop, and both end at `life.stopping`. The console says it first, to a game that has the
     * permission. The SIGTERM comes after it, and alone on a PC, or without the permission. A game that did not look
     * for 5 seconds must live through it to save at all. Call it before SDL_Init, which takes the signal too. */
    if (ruya_lifecycle_catch_sigterm() < 0)
        printf("example: a SIGTERM will not be told\n");
    load_game();
    while (!quit) { /* your game's frames */
        if (ruya_lifecycle_update(&life) > 0) {
            if (life.stopping) {
                printf("example: %d ms to save\n", life.ms_left);
                save_game(); /* it writes nothing if the save could not be loaded */
                ruya_lifecycle_saved(); /* after the last write: the console stops waiting */
                quit = 1;
            } else if (life.resumes != seen) {
                seen = life.resumes;
                printf("example: back after %d ms: open the pause menu\n", (int)life.paused_ms);
            }
        }
        played++; /* play, and draw */
        nanosleep(&frame, NULL);
    }
    ruya_saves_close(saves);
    return 0;
}
```

- **Stopped before your save was loaded? Write nothing:** call `ruya_lifecycle_saved` and quit. Else the empty state of your start screen replaces the player's save.
- **Also save when something important happens.** A crash, Force quit and a power cut give no notice at all.
- **`ruya_lifecycle_saved` means: everything is on the disk, end me.** Call it after your last write, also when that write failed, then quit. If a thread of yours writes, wait for that thread first. The console stops waiting, so the player does not look at a closing screen for 5 seconds. Without the call it waits until the time is over.
- **Call `ruya_lifecycle_update` also while you load.** The console waits 5 seconds for a game that does not look, then it sends the `SIGTERM`. Without `ruya_lifecycle_catch_sigterm` your game ends there, unsaved. With it your game runs on, and the next update still shows `stopping`, with 0 in `ms_left`: save at once, because about 30 seconds after the `SIGTERM` the console kills the game, and the player can do it earlier with Force quit.
- **`ms_left` is 5000 at the start,** whichever way the stop came. It counts the time your game runs, on your game's own clock. The console counts on its own, and its clock decides: be done well before 0.
- **There is one stop.** The console says `Stopping` first and sends the `SIGTERM` after it; both are the same `stopping`, which never goes back to 0.
- **`ruya_lifecycle_catch_sigterm` is the second way in:** for Steam, a PC, a console without these events and a player who turned them off. After it a `SIGTERM` no longer ends your program, so your game must quit by itself. Look at its answer: `-EBUSY` means that your program has a handler already, and nothing was changed.
  - **With SDL** call it before `SDL_Init`, which installs a handler only when nobody else has one. If `SDL_Init` came first, SDL turns the signal into an `SDL_EVENT_QUIT`, and that event does not say whether it was the signal, a closed window or Ctrl+C. Call `ruya_lifecycle_sigterm()` on it only if your game saves and quits on every one of them, without a question.
  - **From a handler of your own** call `ruya_lifecycle_sigterm()`.
  - A child process that your game forks without `exec` still ends on a `SIGTERM`.
- **`resumes` counts how often you came back,** from a pause or from behind Home, and `paused_ms` is how long that was. It comes from the console only: on a PC, and without the permission, it stays 0. Keep the clock check of [What to do](#what-to-do) as well.
- **On a PC nothing happens** and there is nothing to check. `RUYA_DEBUG=1` in the environment prints what your game and the console say to each other.

`samples/chip8` is a game that saves only when it is stopped, this way. *Tested off the console against the [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console); the check on a booted console (`scripts/vm-platform-check.sh chip8`, which closes it ten times) is pending.*

### What the console does

When the player chooses "Close app" in Ruya Hub, or the console must stop it, the shell calls `Session1.Stop(instance)`. `ruya-session` then:

1. if your game is frozen (the Hub froze it, or it sat frozen behind Home), **thaws it first**, so that it can handle the signal;
2. if your game registered for [Lifecycle events](#lifecycle-events-experimental) (experimental), sends it `Resume` (when it was frozen or held) and then `Stopping(5000)`, and waits until you call `SaveDone` or the 5 seconds have passed, never longer. **An app that did not register gets no `Stopping` and no wait: only the `SIGTERM`.** Neither does an app whose profile has been deleted. If the thaw in step 1 failed, the `Stopping` reaches a game that is still frozen and cannot read it: the 5 seconds run out, and the `SIGTERM` stays the safety net, as always;
3. stops the unit and the scope with `systemctl --user stop`: **SIGTERM** to every process of your app. What your game is connected to stays until your game has ended: its D-Bus connections and, for an X11-only game, its X server *(RUY-2491; fixed in the code, the check on a booted console is pending)*. A stop that comes while the sandbox is still being set up, before any of your code has run, ends it at once instead, without a `SIGTERM`;
4. waits up to **30 seconds** (`STOP_GRACE`, RUY-736; it was 5 s before; counted from the moment the `SIGTERM` is sent, after the thaw (T-466), so a slow thaw of a large game does not shorten the time you get; at power off they count from the `Stopping` instead, so the save window is part of them, see [Power off](#suspend-profile-switch-and-sleep));
5. if anything is still running, sends **SIGKILL** to the whole group.

A Windows game in a `.play` package cannot use these 30 seconds: Wine ends its programs at the `SIGTERM` ([What the launcher guarantees](play-packages.md#what-the-launcher-guarantees)).

**Force quit (RUY-736).** The player does not have to wait the 30 seconds: while your game is closing the console shows the closing screen, and if your game has not ended **5 seconds** after Close app the screen offers **Force quit**. Those 5 seconds count from Close app, not from the `SIGTERM`: a registered game that uses its whole save window gets its `SIGTERM` at about the moment Force quit is offered (a change of the closing screen is planned, RUY-1110). If the player takes it, the shell calls `Session1.Kill(instance)` and your game gets **SIGKILL** at once (every process, as in step 5), with no further chance to save; `reason` is then `killed`. A paused game is resumed for the moment before that SIGKILL, and is told nothing. So treat the first 5 seconds as the time you can count on: save and exit well within them. The player may also choose Wait at Home, which leaves you the rest of the 30 seconds.

Then it announces `AppExited(instance, app_id, exit_code, reason)` and the shell updates. The `reason`:

| reason | When | What the player sees |
|---|---|---|
| `quit` | after `Stop`, the app ended within the grace (by itself with any exit code, or by the SIGTERM); or, without a `Stop`, exit status 0, or a status a `.play` package declares a normal end ([`run.exit_codes`](play-packages.md#how-your-game-ends), *experimental*; `exit_code` is then 0) | nothing |
| `killed` | the player chose Force quit, or the 30 seconds passed and the console had to kill it; or something outside killed the whole run (a signal to it, the out-of-memory killer), also while it was frozen (the console then ends it as any other run, ADR-052; built, not yet checked on a booted console) | nothing in v1, an unsaved game may be lost |
| `crashed` | it exited with a non-zero status without being stopped. A signal that ends only your game's own process inside the sandbox is this too, not `killed`: a segfault arrives as status 139, 128 plus the signal's number (a `.play` package's launcher that could not start your game ends with 125) | the toast "<name> crashed" |
| `launch-failed` | it never got as far as running (for instance its Flatpak runtime is missing; a game that starts and then fails exits non-zero and is `crashed`, the one exception being a `.play` package's launcher that ends with 125 and a launch code before your game ran, below), or the console could not tell which Flatpak instance the run is within about 5 seconds after the app started and stopped it, even if the app had begun running and its window showed (a fault of the console, not of the game); or, for a `.play` package, the console's launcher could not start your game and said why (ADR-060: a failed setup step, no runner, damaged files, a full disk or a `${rom}` that got no ROM, the [launch codes](play-packages.md#when-your-game-does-not-start); `Session1.LaunchFailed(instance, app_id, code)` comes directly before this `AppExited`, exit code -1; built, the check on a booted console is pending) | the toast "<name> could not start", with the reason for a launcher's code ("No copy of the game was given to it.") |

So: **exit with status 0 when you finish normally**, and handle `SIGTERM` by saving and exiting ([Saves and data](saves-and-data.md)). The sample's handler only sets a flag; the main loop sees it within a frame, saves, closes the window and returns 0:

```c
/* sample: samples/hello-game/src/main.c */
static volatile sig_atomic_t g_terminate;

static void on_term(int sig)
{
    (void)sig;
    g_terminate = 1; /* only set a flag here; the main loop does the work */
}
```

Some toolkits turn `SIGTERM` into their own quit event (SDL does, as `SDL_EVENT_QUIT`, unless you turn its handler off, as the sample does to keep one code path); Qt does not, so a Qt game installs a signal handler that calls `QCoreApplication::quit()`. Check what yours does. **Test it**: [Testing and debugging](testing-and-debugging.md) shows how to send exactly the console's signal.

What we know about SIGTERM and the Flatpak sandbox: sending `SIGTERM` to **all** processes of a running sandbox at once (what stopping the scope does) was tried three times in a Fedora 44 WSL distribution with Flatpak 1.18.4, and the sample saved each time. The same stop through `ruya-session` and systemd is checked by `scripts/vm-sample-check.sh` (a lead run on the VM; not yet run when this was written). Sending `SIGTERM` only to the `flatpak run` command is **not** a stop: the sandbox kept running in our test.

**A known fault up to console image 0.0.137 (RUY-2491; fixed in the code, the check on a booted console is pending):** Close app also ended your game's D-Bus connection with that first `SIGTERM`, and libdbus by default ends a program that loses its session bus, which may be before your game has saved (seen with Godot, [Engines](engines.md#what-was-proven)); an X11-only game lost its X server the same way. Saving when something changes, or on `Stopping`, which comes before the `SIGTERM`, works on every image.

**If the console's shell restarts.** The shell is your game's Wayland compositor. When it crashes, or hangs and the console restarts it about 30 to 40 seconds later (its watchdog, RUY-483; built, not yet checked on a booted console), your game's Wayland connection is closed without a `SIGTERM` first: a broken connection, not a stop. The restarted shell does not bring your game back to the front: assume it is gone. On a Wayland disconnect (a `wl_display` error, `EPIPE`) exit cleanly; do not try to reconnect, and do not leave a lock or a half-written save behind. What your toolkit does then is its own (most exit with an error; not checked on the console). Save at safe points (step 6 of [What to do](#what-to-do)). Whether your process outlives the shell's restart, and how the console then reports it, is not yet checked on a booted console.

## Lifecycle events (experimental)

**The short way is `ruya-lifecycle`,** one call per frame: [its quick start](#quick-start-save-when-you-are-closed). This section says what it hears from the console, and shows the bus calls themselves for a program that wants to make them.

*Experimental (level 0, [The public surface](api-surface.md)): the service `ruya-platform`, its contract `api/dbus/org.ruyaos.Platform1.xml` (RUY-1098) and the console's side that sends the events (`ruya-session`, RUY-1099) are built and in the console image. On a booted console (0.0.137, `vm-platform-check.sh`, in a VM) a sandboxed app registered, got `Resume` after a thaw and `Stopping` on `Session1.Stop` (the call Close app makes; the check calls it itself, not the shell's button), and its `SaveDone` ended the wait; `Background` has no check on a booted console yet. Off the console, the [developer mock](testing-and-debugging.md) works. Names, arguments and behaviour may change.*

**There is no notice before a freeze.** A normal Home, the Hub and a profile switch freeze your app with no signal at all: the freeze is instant and a frozen app could not act on a notice. You learn of a freeze afterwards, from `frozen_ms` in `Resume`, and from the gap in your clock (rule 1 of [What to do](#what-to-do)), which you keep detecting either way. `Background` comes only when the console keeps your app running behind Home (a hold, for instance while it plays music; ADR-042 and ADR-046).

Through its one bus permission, `--system-talk-name=org.ruyaos.Platform1`, an app can ask to be told about its own lifecycle. The console knows which app, which instance and which profile is calling from the connection itself; you pass no id, and you cannot ask about another app. This holds for apps in a Flatpak sandbox only: a caller that is not one gets `not-an-app`. A `.play` game is such an app and writes no Flatpak permission itself: it asks with [`permissions.platform`](play-packages.md#asking-to-be-told-when-you-are-paused-or-closed) (*experimental*).

- `org.ruyaos.Platform1.Lifecycle.Register` (no arguments, answers a status): from now on this connection receives the three signals below, sent to it alone. Call it once, in one place, after start, from the active profile's app. The answer is `ok`; `not-allowed` when the player turned lifecycle events off for your app (Settings > Privacy, planned; on by default) or your profile is not the signed-in one; `not-an-app` when the call does not come from a Flatpak sandbox; `rate-limited` when you called too often (a burst of 10, then 2 a second, counted per connection and per instance and shared with `SaveDone`) or the instance already has 8 registered connections. The registration ends when the connection closes. **A restart of the service forgets the registration: when `org.ruyaos.Platform1` has a new owner, call `Register` again** (the bus signal `NameOwnerChanged` reaches you inside the sandbox). If the player turns lifecycle events off later, the registration is dropped silently: no signal says so, and only a new `Register` answers `not-allowed`.
- `org.ruyaos.Platform1.Lifecycle.Background`: the console keeps you running behind Home (the Hub's pause reached an app the console does not freeze). You are **not** frozen. Lower your work, keep your sound if you play some. It comes once per such pause, and only if you registered before the pause began.
- `org.ruyaos.Platform1.Lifecycle.Resume` (`frozen_ms`, unsigned 64-bit): you run again after a freeze or a `Background`; `frozen_ms` is how long that lasted, in milliseconds (counted by the console from the pause to the thaw; if the console's session service restarted meanwhile, from its restart). It comes after the Hub's resume, after your profile signs in again, when your last window closes while the Hub is open ([you run on](#the-guide-button-and-ruya-hub-your-game-is-paused)), and right before a `Stopping` when Close app thaws you. It does not say you are in front: a game left behind Home is thawed only when the player brings it back. Use it as you would use the gap of [What to do](#what-to-do) (pause menu, check connections). A console without this service sends nothing.
- `org.ruyaos.Platform1.Lifecycle.Stopping` (`deadline_ms`, unsigned 32-bit; the console sends 5000, and never more than 60000): the console is about to stop you (Close app). Save now, and once your data is on disk (after `fsync`) call `org.ruyaos.Platform1.Lifecycle.SaveDone`: it ends the console's wait, and you may be stopped at once. If the deadline passes first, the console stops you anyway; a late `SaveDone` answers `ok` and is ignored. The stop's `SIGTERM` follows as described in [Stopping](#stopping-quit-crashed-killed), so the `SIGTERM` path stays your safety net. `SaveDone` is valid once per `Stopping`; with no `Stopping` before it, it answers `not-allowed`. Power off and restart send `Stopping` too, but there the 5 seconds are part of the 30 seconds before `SIGKILL` ([below](#suspend-profile-switch-and-sleep)); a profile switch never sends it (a switch freezes you).

What this does not change: you still cannot refuse or delay a pause or a stop, and the console will not wait for your answer longer than the deadline.

**The sample** (`samples/platform-demo`, C with sd-bus, CC0; RUY-158) does all of this, and its `make test` runs it against the developer mock ([Testing the Platform API off the console](testing-and-debugging.md#testing-the-platform-api-off-the-console)). It registers after start, with the signal matches set up first, and again when the service was restarted (`on_owner`), and runs on when there is nothing to register with:

```c
/* sample: samples/platform-demo/src/platform-demo.c */
    /* The match first, so no signal is missed between Register and it. */
    r = sd_bus_match_signal(bus, NULL, PLATFORM, PLATFORM_PATH, LIFECYCLE, NULL, on_lifecycle, NULL);
    if (r >= 0)
        r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, LIFECYCLE, "Register", &error, &reply, "");
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        int no_service = sd_bus_error_has_name(&error, SD_BUS_ERROR_SERVICE_UNKNOWN);
        if (no_service)
            printf("no Platform service: running without lifecycle events\n");
...
}
```

The signal handler only notes a `Stopping`; the main loop keeps the clock check as its primary path, then saves (written, `fsync`ed, renamed) and only then answers `SaveDone`:

```c
/* sample: samples/platform-demo/src/platform-demo.c */
    } else if (strcmp(member, "Stopping") == 0) {
        uint32_t deadline_ms = 0;
        if (sd_bus_message_read(m, "u", &deadline_ms) >= 0)
            printf("Stopping: saving, %u ms left\n", (unsigned)deadline_ms);
        g_stopping = 1; /* the main loop saves and answers */
    }
...
        if (gap > PAUSED_GAP) {
            printf("a gap of %.0f ms: we were frozen, pausing the game\n", gap * 1000.0);
...
    err = save_game(frame);
    if (err != 0)
        printf("save failed: %s\n", strerror(err));
    if (bus && g_stopping)
        lifecycle_save_done(bus);
```

**From QML (planned: not available to apps yet).** The `RuyaPlatform` QML module (`shell/kit/platform`, ADR-015 A3.1; RUY-1407) binds the same interface one to one: the singleton `Lifecycle` has `registerInstance()` (`Register`; `register` is a reserved word in C++) and `saveDone()`, each returning a call number and answered by `registerInstanceFinished(call, status)` and `saveDoneFinished(call, status)` with the status word above, unchanged (`failed` also when the call never reached the service), and the signals `background()`, `resume(frozenMs)` and `stopping(deadlineMs)`. With `RUYA_SERVICES=mock` (the default off Linux) it answers from an in-memory mock that behaves as the service does, so your QML tests run offscreen ([Testing and debugging](testing-and-debugging.md#testing-the-platform-api-off-the-console)). The module reaches an app only with the `org.ruyaos.Platform` runtime extension (Kit-3), which is not built yet: do not build against it yet.

```qml
import RuyaPlatform

Connections {
    target: Lifecycle
    function onStopping(deadlineMs) { game.save(); Lifecycle.saveDone() }
    function onResume(frozenMs) { if (frozenMs > 0) game.pause() }
}
```

Call `Lifecycle.registerInstance()` once, after start (in `Component.onCompleted`). The module does not register again by itself after a restart of the service, and does not tell you of one yet.

## Suspend, profile switch and sleep

- **Suspend/resume:** the console does not stop apps when it goes to sleep, so you resume where you were. **You sleep frozen** *(experimental, ADR-051, RUY-1548; built, not yet checked on a booted console)*: right before the console sleeps, whatever started the sleep, your game is frozen the same way the Hub freezes it (the table above), and the wake does not thaw it: the console wakes with Ruya Hub over your paused game, and you run again when the player chooses Resume (or B, Guide, your Running card). You are not told; expect the gap of a Hub pause plus the time asleep. Do not rely on wall-clock time being continuous across a resume (clamp your frame time, as the sample does). Suspending with the shell on the real display is **not working yet** (T-166). **Right after a resume the console may freeze you** until the player continues *(experimental, RUY-707)*: when player 1's controller is not connected after the wake, "Who's playing?" opens over your game (see [the sleep case above](#what-the-player-sees)). Detect the gap from the clock (rule 1 of [What to do](#what-to-do)), as after the Hub. If the player switches profile there, you stay frozen and kept under the previous profile and are thawed when that profile signs in again.
- **Switching profiles (T-165, built; VM check pending, not yet seen on hardware):** when your player's profile leaves (Switch profile in the Hub or the picker, signing out, or the console locking itself when idle), your game is **frozen** the same way the Hub freezes it (the cgroup freezer on your unit and every Flatpak scope, the table above), and its window is hidden. It is not told: save when the player reaches a checkpoint instead of relying on being warned. It stays frozen while any other profile plays, for minutes or days, and is thawed when your profile signs in again; it is then in front again, unless the player had left it behind Home, where it stays frozen until they bring it back. Expect the same gap as after the Hub (detect it from the clock, rule 1 of "What to do" above) and, online, a dropped connection. When your game is closed while it is frozen, Close thaws you first and then sends `SIGTERM`, as always.
- **Power off and restart (RUY-888; built, not yet checked on a booted console):** before the console goes down it stops every running game, of every profile, one right after the other. A frozen game (behind the Hub, behind Home, or of a profile that switched away) is thawed first. A game that registered for [Lifecycle events](#lifecycle-events-experimental) first gets `Stopping(5000)` and its `SIGTERM` when it calls `SaveDone` or at 5 seconds; every other game gets its `SIGTERM` at once. Either way `SIGKILL` comes about 30 seconds after the console started stopping it: at power off the save window is part of those 30 seconds, not added to them (experimental, not yet in the image). The stops are sent without waiting for any game to end, so all games get their `SIGTERM` at almost the same moment. The console waits at most about 35 seconds in total for all of them, then the system goes down whatever is still running. The `SIGTERM` is the same one Close app sends, and so is the exit reason (`quit`, or `killed` past the grace), so your game does not need to tell the two apart. Your quit path runs at power off too: save your settings and progress there. Treat 5 seconds as the safe budget (see [Stopping](#stopping-quit-crashed-killed)). **No `SIGTERM` at all** comes with a held power button, a power cut, a kernel panic or a forced reboot (`reboot -f`): only saves you made earlier survive those. Before this change, a frozen game was killed at power off without a `SIGTERM`.
- **A game frozen for a long time:** besides a Hub that is left open, a game can sit frozen behind Home for as long as the console runs. If the console restarts its shell meanwhile, the frozen game is thawed at the next sign-in (the shell's sweep, `02` section 1.6), and you simply see a long gap.

## Screens for the sofa

The player sits about 3 m from a TV. These rules are the console's own design rules ([04 design system](../specs/04-design-system.md), [02 shell](../specs/02-shell.md) section 4.3); follow them in your menus too:

- **Text:** body text 30 px at 1080p, **nothing smaller than 24 px**. Scale everything with the window (720p and 4K must look the same). The built-in 8 px font of `SDL_RenderDebugText` at scale 3 is exactly 24 px, which is why the sample draws it at 3x.
- **Safe area:** keep everything the player must read or press **inside 5 % of the screen at every edge** (96 by 54 px at 1080p). TVs crop their edges (overscan), and the player can set the console's screen edge from 0 to 10 %. Backgrounds fill the whole screen, text and buttons do not.
- **Focus is never ambiguous:** the focused item has an obvious ring or highlight; some item is always focused when a menu opens; moving off the edge does not lose focus; focus is restored when a menu closes.
- **Controller conventions:** A accepts, B goes back, D-pad and left stick move, Start opens a menu. Hold Up or Down: the focus repeats after about 400 ms, then accelerates.
- **Back from your top menu is not "quit":** there is nothing to quit to; the Guide is the way out.
- **No pointer and no keyboard needed.** If you need text (a name), use your own on-screen keyboard: the console does not offer one to apps.
- **Idle inhibitor (RUY-561, not yet seen on hardware):** if your game asks the compositor to keep the screen on (Wayland `idle-inhibit`, which SDL does with its screen saver off), that holds only while your game is in front: not behind Home, not under the Hub, not frozen, not while another profile is signed in. Create it once; the console takes it back by itself when you are in front again. Sound alone keeps the screen from turning off and the console from sleeping, but does not keep the screen saver away (RUY-562); a game that must keep the saver off uses the idle inhibitor. An inhibitor created by your own process on any of its surfaces (for example a video subsurface, RUY-578) counts as your game's while one of your windows is in front; it is per app, not per window. Another app's inhibitor never counts for you.
- **Hide the mouse cursor** unless the mouse moved recently (the shell shows its own pointer only after movement and hides it after 3 seconds).

## Checklist

- [ ] The game draws full screen at any size (test 720p, 1080p and 4K) and does not ask to be windowed.
- [ ] Nothing the player must read or press is closer than 5 % to an edge; text is at least 24 px at 1080p.
- [ ] The time step is clamped, and a gap of a second or more (the Hub froze the game) pauses your own game or at least re-syncs timers, instead of fast-forwarding or teleporting.
- [ ] The game pauses by itself when its toolkit reports a focus loss (the Hub with "Pause games" off leaves it running under the Hub, without input).
- [ ] After a long gap every network connection is checked and, if needed, re-established before play continues; offline play needs nothing.
- [ ] Progress is saved at checkpoints, not only on `SIGTERM`: a frozen game can also be ended by a power cut or the out-of-memory killer.
- [ ] Tested with a freeze of 10 seconds and one of 10 minutes ([Testing and debugging](testing-and-debugging.md)).
- [ ] Close app right after progress was made: the next start has it. The game looks for `stopping` (or `Stopping`) in every loop, also while it loads, and says "saved" only after its last write.
- [ ] `SIGTERM` saves within a second or two and exits with status 0, also as the first thing it sees after a long freeze; nothing waits for a dialog on shutdown.
- [ ] No exit button, no "home" button, no use of Esc or B to quit.
- [ ] A game that cannot open a window exits with an error message, it does not hang.
- [ ] Menus work with a controller only, with a visible focus.

## Sources

On 2026-12-28 the statements about what works on a booted console were checked against the log of `scripts/vm-platform-check.sh` on 0.0.137.

Checked on 2026-11-11 against: `api/dbus/org.ruyaos.Session1.xml`; for the lifecycle events (RUY-1098, 2026-11-23): `api/dbus/org.ruyaos.Platform1.xml`, `services/ruya-platform/src/lifecycle.rs`, `door.rs` and `identity.rs`; `services/ruya-session/src/spawner.rs` (`launch_command`, `unit_name`), `systemd.rs` (stop and kill through `systemctl`), `session.rs` (`STOP_GRACE`, `exit_reason`), `main.rs` (no display env outside the dev mode); `shell/compositor/Compositor.qml` (`sendFullscreen`); `shell/src/input/KeyRouter.h`; `docs/specs/02-shell.md` sections 1.5, 4.3; `docs/specs/04-design-system.md` sections 1, 2; `docs/specs/00-overview.md` ADR-002 (T-123 result), ADR-004; `docs/specs/03-services-and-apps.md` sections 4.1, 4.6; task files T-147, T-164, T-165, T-166, T-198; `docs/dev-setup.md` (display and T-166 status); the SIGTERM tests described above (WSL, `samples/hello-game`); for the pause (T-468): `services/ruya-session/src/session.rs` (`freeze`, `thaw`, `stop` thawing first, the grace's clock read after the thaw since T-466; `RECLAIM_AFTER`, `tick`, `sync_audio`), `spawner.rs` (`reclaim_command`, `RECLAIM_PERCENT`, `park_audio_command`), `services/ruya-devices/src/park.rs` (which streams are parked and how they go back), `systemd.rs` (`freezer`: `systemctl --user freeze|thaw` on the unit and its active scopes, each bounded to 5 s), `dbus.rs` (Freeze and Thaw in order); `shell/qml/HubPause.qml`, `shell/qml/Shell.qml` (`hubPause`, `closeApp`, `foregroundInstance`: no play time while the Hub is open, `fallbackFront`), `shell/src/settings/DeviceSettings.cpp` (`hub/pauseGames`); `shell/compositor/Compositor.qml` (only `sendFullscreen`, no `activated` or `suspended` state); `docs/specs/02-shell.md` section 1.6; ADR-033; `docs/specs/03-services-and-apps.md` section 4.1; `samples/hello-game/src/main.c` (`dt` clamp); a freeze test on 2026-11-11 (Fedora 44 under WSL, systemd 259, a Python stand-in game in a transient user service: clocks, timers, sockets, signals, freeze 0.5 s and thaw 7 ms); for the profile switch (T-165, 2026-11-13): `services/ruya-session/src/session.rs` (`profile_changed`), `dbus.rs` (`watch_active_profile`, `follow_active`), `shell/qml/HubPause.qml` (`sweep`), `shell/qml/Shell.qml` (`appFrozen`, `fallbackFront`). For the sample (RUY-158, 2026-11-23): `samples/platform-demo/src/platform-demo.c` and its `tests/`, run against `ruya-platform-mock`; its `make test` was not yet run on Linux when this was written. **Not checked:** what a Wayland client receives around the freeze (keyboard leave and enter, frame callbacks), a Flatpak game, a game's sound, and the numbers on real hardware.
