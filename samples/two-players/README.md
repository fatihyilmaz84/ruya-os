# Two Players

A tiny game for one to four people (one C file, SDL 3, CC0): each controller moves a square. It is the sample for **more than one player**: the console's player 2 is player 2 in the game too, in the colour they chose. The guides are [Controller input](../../docs/developers/controller-input.md#more-than-one-player-which-player-is-it-experimental-ruy-2299) and [Who is playing](../../docs/developers/players.md); the sample for a game with saves and a lifecycle is [hello-game](../hello-game/README.md).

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
| Each player in the colour they chose, and "controller away" as the console says it | `look_who_changed`, `draw`, with [`ruya_players_update`](../../sdk/README.md) (experimental) |
| Another person in a seat starts at zero, also when nothing else changed; the points from before stay under "Results" | `look_who_changed`: it compares `person`; `put_aside` |
| Somebody who comes back cannot be recognised: they are a new person too | the same |
| The console's first answer, however late, costs nobody a point | `answered` |
| A player who left is not drawn any more; the points go to the results when somebody else comes | `person_at`, `draw` |
| The button's name as this controller has it: A, or Cross | `south_of` (`SDL_GetGamepadButtonLabel`) |
| Rumble on the controller of the player who pressed | `button_down` |
| A number and not only a colour for each player; text of 24 px at 1080p | `draw` |

Off RuyaOS, or without the permission below, the players are whoever has a controller, in the game's own colours, and a player whose controller went keeps the place. The button's name can be wrong when the player remapped the controller ([Controller input](../../docs/developers/controller-input.md#more-than-one-player-which-player-is-it-experimental-ruy-2299)).

The sample is the players and nothing else: no saves, no sound, no `Register`.

## Build and test

```sh
make              # needs SDL 3 (SDL3-devel) and pkg-config
make test-window  # the whole game without a screen or RuyaOS, with controllers that SDL makes itself; it leaves the PC's own alone
make test         # that, then the game with no console and against the developer mock: join, leave, away, a swap, a restart
```

To play it alone on a Linux PC, start `./two-players --windowed` and, in another terminal, `sudo python3 ../../sdk/tools/test-pads.py`: two controllers you plug, unplug and press by typing. With `--seats` they say player 1 and 2, as on RuyaOS.

`make test` needs the mock: build it with `(cd services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)`, or set `RUYA_PLATFORM_MOCK`. To play the console yourself, start the mock with `scenarios/players.json` as in [Trying it on your PC](../../docs/developers/players.md#trying-it-on-your-pc), and this game with the mock's bus as its system bus: `DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS ./two-players --windowed`.

As a Flatpak, to run it on the console: `flatpak-builder` with `org.example.TwoPlayers.json`, the same way as [hello-game](../hello-game/README.md). Its permissions are the screen, the graphics card, `--device=input` for the controllers and `--system-talk-name=org.ruyaos.Platform1` to ask the console who plays.

In a game of your own, copy `ruya-input`, `ruya-players` and `ruya-bus` (each a `.c` and a `.h`) from `sdk/` beside your source.
