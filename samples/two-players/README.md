# Two Players

A tiny game for one to four people (one C file, SDL 3, CC0): each controller moves a square. It is the sample for **more than one player**: the console's player 2 is player 2 in the game too. The guide is [Controller input](../../docs/developers/controller-input.md#more-than-one-player-which-player-is-it-experimental-ruy-2299); the sample for a game with saves and a lifecycle is [hello-game](../hello-game/README.md).

```sh
two-players              # full screen
two-players --windowed   # a window; Esc quits (a test window)
```

| What the guide asks | Where it is in `src/main.c` |
|---|---|
| The place of a player is the console's player number; where nobody knows it (0, a PC) the first free place | `controller_added`, `place_for`, with [`ruya_input_seat`](../../sdk/README.md) (experimental) |
| A controller that appears is a player who joins, one that goes a player who leaves; no "press A to join" | `controller_added`, `controller_removed` |
| A player whose controller went keeps the place, shown as "controller away" | `struct player`, `draw` |
| A fifth controller waits, and gets a place when one is free | `controller_removed` |
| The button's name as this controller has it: A, or Cross | `south_of` (`SDL_GetGamepadButtonLabel`) |
| Rumble on the controller of the player who pressed | `button_down` |
| A number and not only a colour for each player; text of 24 px at 1080p | `draw` |

On RuyaOS "controller away" shows only for a player who left: a controller that ran flat stays in the game and is silent, and SDL cannot tell (the console can: [Who is playing](../../docs/developers/players.md)). The button's name can be wrong when the player remapped the controller (both in the guide).

The sample is the controllers and nothing else: no saves, no sound, no `Register`.

## Build and test

```sh
make         # needs SDL 3 (SDL3-devel) and pkg-config
make test    # the whole game without a screen or RuyaOS, with controllers that SDL makes itself; it leaves the PC's own alone
```

To play it alone on a Linux PC, start `./two-players --windowed` and, in another terminal, `sudo python3 ../../sdk/tools/test-pads.py`: two controllers you plug, unplug and press by typing. With `--seats` they say player 1 and 2, as on RuyaOS.

As a Flatpak, to run it on the console: `flatpak-builder` with `org.example.TwoPlayers.json`, the same way as [hello-game](../hello-game/README.md). Its permissions are the screen, the graphics card and `--device=input` for the controllers.

In a game of your own, copy `sdk/ruya-input.c` and `sdk/ruya-input.h` beside your source.
