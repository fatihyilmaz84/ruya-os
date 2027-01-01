# Audio and video

How sound gets from your game to the speakers, what the console does with the output, which codecs you can count on, and what is not there yet (HDR, VRR). A game started by the console gets its own PulseAudio-compatible sound server (T-365): write your audio normally.

*Checked against the code as of 2026-11-12, "Sounds in a Qt app" as of 2026-12-24, the one lasting output (rules 2, 4 and 6) as of 2027-01-01, GPU buffers as of 2026-12-27. Items marked **planned** are not built yet.*

## The rules

1. **Play sound through PulseAudio's protocol**: ask for `--socket=pulseaudio` and use SDL audio, OpenAL, FMOD, Wwise, Qt Multimedia (Qt apps: see [Sounds in a Qt app](#sounds-in-a-qt-app)) or any engine's default Linux backend. The console runs PipeWire and offers the pulse protocol to apps (ADR-010); PipeWire's own API is not offered to profile apps.
2. **Open the default device. There is one, and it never goes away.** It is called "RuyaOS" and stays when the TV is switched off, a headset is plugged in or the player chooses another output: the console moves the sound behind it, and your stream sees nothing of that. Do not offer an output picker. The real outputs, their volumes and the console's other sound are not visible to your game and cannot be changed by it; an output or microphone of its own that a game adds is removed. (RUY-2536; VM and hardware checks pending.)
3. **Do not build a master volume.** The controller's volume buttons and the volume overlay belong to the console and change the system volume. Give the player music and effects sliders if you like.
4. **Survive having no sound server**: when it could not start, your game runs without one and opening a device fails. Do not exit; play on without sound. An output that is missing (no HDMI sound, a headset that just disconnected) is not such a case: you play into the same device and nothing is heard. The sample does this (`open_audio`).
5. **Label your stream**: set the *game* role (`media.role=game`; SDL: `SDL_HINT_AUDIO_DEVICE_STREAM_ROLE` set to `game`), so the console's sound policy can tell your game's stream from a video player's. The console's sound policy (ducking, spec 02 section 5) is designed around stream roles; how much of it is built for app streams is not verified.
6. **Expect silence while the player is in Ruya Hub.** Your game is frozen there, so your stream is not fed and plays nothing; the console also takes your profile's device off the real output while you are frozen (so the sound card can go idle) and puts it back at the thaw (not yet heard on hardware). Your stream stays open and you see nothing of it. After a freeze you are asked for a few seconds of sound, not the whole pause (rule 7). The names of the console's sound devices are not an API. Nothing to do in your code, except that music or video that follows a clock should re-sync after the pause (what the player hears at the thaw has not been checked on hardware yet) ([Full screen and lifecycle](fullscreen-and-lifecycle.md)).
7. **A playback stream that starves for 5 s is paused** by the sound server and resumes at your next write. This happens frozen or not: a game that only feeds sound on events, or a player that stops writing on a menu, gets it too. It is not an error: the stream stays connected, and you need not reopen it. Not verified yet: what libpulse reports to you at that moment, how much later the first sound after such a pause starts, and whether recording streams are touched. If your timing after a long silence matters (a rhythm game, voice chat), keep writing silence; that costs nothing. The 5 s is a tuning value of the console, not a promise.
7. **Keep latency sensible.** Buffers of about 20 ms or less for effects; do not rely on exact figures yet, they have not been measured on the console.

## Sounds in a Qt app

**Qt's sound output has two faults that can end your app.** They are Qt's, in the console's runtime included; the console's own programs do not play through it.

- **It aborts the app after the sound server restarted.** While Qt has no connection (at least 3 s after a restart, and for good when Qt's one retry fails), every start of an output ends the process with `pa_context_get_state: Assertion 'c' failed`. Everything that plays through Qt opens it: `QAudioSink`, `QSoundEffect`, `MediaPlayer` with an `AudioOutput` (its start and every seek), `Video`. Seen with Qt 6.11.3; 6.12.1 has the same code. Qt has no call that tells you. A restart of the sound server is rare, and it ends your app only.
- **`SoundEffect` (`QSoundEffect`) can hang the app.** In every Qt before 6.12.2 it can end a finished sound on the wrong thread; the app's event loop then spins for ever (QTBUG-151895). Do not use it.

For sounds of your own prefer SDL audio (below) or another library that speaks the pulse protocol itself. A video or music player in Qt can keep `MediaPlayer` for decoding and take the sound from a `QAudioBufferOutput` (Qt 6.8, FFmpeg backend) to such a library. If you play through Qt all the same, do it with one `QAudioSink` that you start once and never stop or reopen: after a restart it is silent, but it does not end your app. `MediaPlayer` with an `AudioOutput` cannot do this.

The console's own cues (move, select, back, ...) come with RuyaKit's components *(planned for apps, experimental)*: play one yourself through its `Sfx`, never from a file. They do not go through Qt, and your app needs no QtMultimedia for them. Without `--socket=pulseaudio` they are silent, and the app logs one line about it. When the connection to the sound server is lost, they try once more at once, then again on the next cue. After your profile's sound server restarts, though, a sandboxed app reaches the new one only when the app is started again; until then its cues are silent.

## Example: SDL 3

A short sound effect, with no failure when there is no device (from `samples/hello-game/src/main.c`):

```c
/* sample: samples/hello-game/src/main.c */
static void open_audio(void)
{
    SDL_SetHint(SDL_HINT_AUDIO_DEVICE_STREAM_ROLE, "game"); /* the console can tell a game from a video */
    SDL_AudioSpec spec = {SDL_AUDIO_F32, 1, 48000};
    g_audio = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, NULL, NULL);
    if (g_audio)
        SDL_ResumeAudioStreamDevice(g_audio);
    else
        fprintf(stderr, "hello-game: no audio output (%s)\n", SDL_GetError());
}
```

`SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK` is "the default output", which is what you want; SDL moves the stream when the default changes.

## How the sound reaches the speakers

- **One PipeWire for the whole console**, run by the shell's own session (ADR-010). Profile users do not run their own against the hardware; the console switches that off for them.
- **A sound server per profile (built, T-365).** Before your app starts, `ruya-session` starts a PulseAudio-compatible server for your profile and points `PULSE_SERVER` at its socket; Flatpak's `--socket=pulseaudio` binds it into your sandbox. It offers only the **pulse protocol**: do not expect the PipeWire socket (OpenAL-soft and SDL fall back to pulse by themselves).
- **The output follows WirePlumber's choice**: HDMI, analog, USB or Bluetooth, preferring the device that was connected most recently, with a toast when it changes (spec 02 section 5, spec 03 section 2.3). Audio output switching while a game plays (a Bluetooth headset connects) must be handled by your audio library: nothing for you to do but not crash.
- **Volume**: the master volume and mute are the console's (`org.ruyaos.Devices1`, the volume keys). The console also has UI sound effects and an ambient loop; the ambient loop is muted whenever an app is in front (spec 02 section 5).
- **Not built yet:** applying the console's "media" level to app streams (B-007), per-app volume.

## Codecs: what you can rely on

- **The image** carries the full codec set (RPM Fusion ffmpeg, GStreamer freeworld, VA-API drivers; ADR-009). **A Flatpak does not see the host's codecs**: it gets what its runtime and the runtime's extensions have.
- With the freedesktop runtime, Flatpak installs the extension `org.freedesktop.Platform.codecs-extra` together with the runtime (it did in our test of `org.freedesktop.Platform//26.08`); `org.freedesktop.Platform.ffmpeg-full` is the larger FFmpeg build. The spec says the console's store installs them on first boot (spec 03 section 6); **that is not built**, so on a console without network and without them, only what your runtime ships is there.
- **Safe choice for game video and audio:** formats that need no patent licence and ship in the runtime or in your own app: **VP9 or AV1 video, Opus or Vorbis audio, WebM or Ogg containers**, or your engine's own decoder (Bink, Theora, ...). H.264, HEVC and AAC work only where the runtime's codec extension is present.

## Hardware video decode and output

- **Decode:** on the host, VA-API drivers for Intel, AMD and NVIDIA are in the image. Whether your Flatpak reaches them depends on the runtime's GL and VA-API extensions; the spec's check is running `vainfo` inside the sandbox on real hardware. **Not verified.** Do not assume hardware decode; fall back to software decode.
- **Output size:** the display's mode; 720p, 1080p and 4K are the design targets. See [Full screen and lifecycle](fullscreen-and-lifecycle.md).
- **HDR and VRR (variable refresh) are not supported** and out of the first release's scope (spec 00, scope list). Render in SDR (sRGB).
- **GL:** the compositor gives apps GPU buffers through `linux-dmabuf`; ask for `--device=dri`. Without a GPU (a virtual machine) your game renders in software; check speed on real hardware.

## Checklist

- [ ] `--socket=pulseaudio` is in the manifest, nothing else for sound.
- [ ] A Qt app plays no sound through `SoundEffect`, `Video` or `MediaPlayer` with an `AudioOutput` ([Sounds in a Qt app](#sounds-in-a-qt-app)).
- [ ] Sound plays on the default device and keeps playing when the default changes.
- [ ] The game starts and runs with no audio device.
- [ ] Your stream has the *game* role.
- [ ] No master-volume slider of your own; music and effects sliders are fine.
- [ ] Video uses VP9 or AV1, or software decoding is acceptable if H.264 is missing.
- [ ] No HDR or VRR assumptions.

## Sources

Checked on 2026-11-12 against: `docs/specs/00-overview.md` ADR-009, ADR-010 and the scope list; `docs/specs/03-services-and-apps.md` section 4.1 (the per-profile pulse servers, T-365) and `image/rootfs/usr/share/pipewire/ruya-profile-pulse.conf` (`pulse.idle.timeout`, RUY-425); `docs/specs/02-shell.md` section 5; `docs/specs/03-services-and-apps.md` sections 2.3, 6; `docs/STATUS.md` (B-007; the 2026-11-06 Inbox line on `EGL_WL_bind_wayland_display`); `docs/tasks/T-164-per-profile-wayland-sockets.md`; `image/build/30-codecs.sh` and `20-base.sh` (PipeWire, pulse, codecs on the host); `services/ruya-store` (no codec-extension installer exists: `grep codecs-extra` finds nothing); the output of `flatpak install` of `org.freedesktop.Platform//26.08` (the codecs-extra extension is installed with it); `samples/hello-game/src/main.c` (audio, tried with SDL's dummy audio driver only). "Sounds in a Qt app" checked on 2026-12-24 against: `docs/specs/00-overview.md` ADR-015 A4.3 and its amendments (Qt's faults); `shell/kit/cues/SoundConnection.cpp`, `CueOutput.cpp` and `PulseServer.cpp`; `shell/kit/apphost/AppSfx.cpp` (no socket, one log line); `image/rootfs/usr/lib/systemd/user/ruya-pulse@.service` (a restart makes the socket's folder anew).
