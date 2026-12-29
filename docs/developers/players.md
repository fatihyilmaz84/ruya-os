# Who is playing

Up to four people play on one console, each on their own controller. Your game can ask who sits there: which seats are taken, whether a seat has lost its controller, and the colour each person chose. So "Player 2" in your game wears the same colour as on the console.

*Experimental (level 0, [The public surface](api-surface.md)): `org.ruyaos.Platform1.Players`, contract `api/dbus/org.ruyaos.Platform1.xml` (RUY-2362). Built and tested off the console; the check on a booted console (`scripts/vm-platform-check.sh players`) is pending. Names, arguments and behaviour may change.*

**You do not need it to read controllers.** Pad *n* is player *n* ([Controller input](controller-input.md)): a game that only wants input never calls this.

## What your game may know

This part is open to every sandboxed app that has the console's door, whatever opened it: a Flatpak with `--system-talk-name=org.ruyaos.Platform1`, a `.play` package with any word of `permissions.platform` or with `requires.rom`. The player is not asked, because nothing here says who somebody is: a seat, a colour and the words "Player 2".

A person's player name, picture and an ID made for your game are **planned** (RUY-2363). They come only after that person's own yes, which the console asks for in the door itself. Until then `shared` is always false, and `id` and `avatar` are empty.

**The pictures' licence** (planned with the above): the console's avatars are RuyaOS's own work under CC BY-SA 4.0. A game that shows a player's avatar on the console needs no credit line of its own, because the console gives the credit (Settings, About); a picture used anywhere else is credited as "Avatars by the RuyaOS project, ruyaos.org, CC BY-SA 4.0" and keeps that licence.

You never learn the name on the console, whether there is a PIN, who else has a profile, or which controller somebody holds.

## Asking

- `org.ruyaos.Platform1.Players.GetPlayers` `() -> (status s, players aa{sv})` answers the whole table, by seat. From an `ok` on, this connection hears the signal below, until it closes. No `Lifecycle.Register` is needed.
- `org.ruyaos.Platform1.Players.PlayersChanged` (no arguments) says that `GetPlayers` would now answer something else. Call it again. It is sent to your connection alone, and once: the next one comes only after another `GetPlayers` that was `ok`, however much changes in between.

Set up the signal match **before** the first call. Never work out from the signals what changed: ask, and draw what you got. **One call at a time:** wait for the answer before you ask again, because the answers to calls that overlap on one connection may come in another order.

Each player has these keys:

| Key | Type | What it is |
|---|---|---|
| `slot` | u | the seat, 1 to 4, and the number of the player's pad |
| `away` | b | no controller of this seat is connected now |
| `color` | u | the colour the person chose, `0xRRGGBB` |
| `name` | s | "Player 1" to "Player 4", in English |
| `shared` | b | false: nobody shares a name with a game yet |
| `id` | s | empty while `shared` is false |
| `avatar` | s | empty while `shared` is false |

Skip a key you do not know: more may come.

| Status | What to do |
|---|---|
| `ok` | draw the players |
| `not-allowed` | your game's profile is not the signed-in one; ask again when you run again (a clock gap, or `Resume`) |
| `rate-limited` | you called too often (a burst of 10, then 2 a second), or 8 other connections of your game follow the players; wait a second |
| `not-an-app` | the call does not come from a sandbox |
| `failed` | go on with one player |

**Never poll:** ask once, then only after `PlayersChanged` (and after a pause or a restart of the service, below). The budget is shared with your game's other calls to the console, `SaveDone` included.

`players` is empty unless the status is `ok`. A console without this interface answers a D-Bus error: go on with one player.

## Rules

1. **Seat 1 is always there.** It is the person who signed in. Seats 2 to 4 are there while somebody sits in them, and there may be gaps: 1 and 3.
2. **`away` never blocks seat 1.** A seat is away when its controller is off or has flat batteries. Seat 1 is also away when the person signed in with the keyboard, and then no controller will come. Show it, pause if your game likes to, and always let the player go on.
3. **Write "Player 2" in the player's language.** `name` is English. While `shared` is false, make your own words from `slot`.
4. **Colours are not unique.** Two people may have chosen the same one, and every guest is the same grey. Tell players apart by their number, and use the colour beside it.
5. **A seat is a place, not a person.** When another person takes a taken seat, a connection that follows always sees that seat empty once: its next `GetPlayers` leaves it out, and a `PlayersChanged` follows that answer. So on one connection, while `org.ruyaos.Platform1` keeps its owner, somebody who stays in a seat from one answer to the next is the same person. Nothing is known across a new connection, a new owner of the name or a new run of your game: treat everybody in seats 2 to 4 as a new person then, and save nothing on disk by seat or colour. When a seat goes empty, pause or drop that player, but keep their score until the game ends; never delete anything because of it.
6. **Your profile's turn.** While another profile is signed in, your game is frozen and hears nothing. When it is back it hears one `PlayersChanged`, if anything is different. If you asked meanwhile and got `not-allowed`, nothing follows: ask again after `Resume` or a gap in your clock.
7. **The console may restart its service.** Then nobody follows the players any more. When the bus says that `org.ruyaos.Platform1` has a new owner (`NameOwnerChanged`, which reaches you inside the sandbox), call `GetPlayers` again, and [`Lifecycle.Register`](fullscreen-and-lifecycle.md#lifecycle-events-experimental) too if you use it. You cannot know whether the people in seats 2 to 4 are still the same.
8. **For a moment there may be seat 1 alone.** While the console's controller service does not answer, `GetPlayers` gives seat 1 only, and a `PlayersChanged` follows when it is back. Treat it as any change: pause or drop the players who are gone, keep their scores until the game ends, and never delete anything because of it.
9. **Names later.** When `shared` is true (planned) show `name` as it is; it can turn true or false while you play, for the same person. Never key anything on `id` or `avatar` while `shared` is false: they are empty for everybody.

## Example

From the sample [`samples/platform-demo`](../../samples/platform-demo/README.md) (C, sd-bus, CC0). These are excerpts; copy `samples/platform-demo` to start. The matches first, then the first question.

```c
/* sample: samples/platform-demo/src/platform-demo.c */
    int r = sd_bus_match_signal(bus, NULL, PLATFORM, PLATFORM_PATH, PLAYERS, "PlayersChanged",
                                on_players_changed, NULL);
    if (r >= 0)
        r = sd_bus_match_signal(bus, NULL, "org.freedesktop.DBus", "/org/freedesktop/DBus",
                                "org.freedesktop.DBus", "NameOwnerChanged", on_owner, NULL);
```

The signal only notes that it is time to ask. The main loop asks without waiting for the answer, so no frame is late:

```c
/* sample: samples/platform-demo/src/platform-demo.c */
        if (bus && !g_asking && g_ask_players > 0 && now >= g_ask_players) {
            g_ask_players = 0; /* the answer comes later: a call never holds up a frame */
            g_asking = sd_bus_call_method_async(bus, NULL, PLATFORM, PLATFORM_PATH, PLAYERS, "GetPlayers",
                                                on_players, NULL, "") >= 0;
        }
```

The answer is the whole table, one record after the other, and each record's keys come in any order:

```c
/* sample: samples/platform-demo/src/platform-demo.c */
    printf("players:");
    if (sd_bus_message_enter_container(m, 'a', "a{sv}") >= 0)
        while (sd_bus_message_enter_container(m, 'a', "{sv}") > 0)
            if (print_player(m) < 0 || sd_bus_message_exit_container(m) < 0)
                break;
```

```c
/* sample: samples/platform-demo/src/platform-demo.c */
static int print_player(sd_bus_message *m)
{
    const char *key = NULL;
    uint32_t slot = 0, color = 0;
    int away = 0, r;
    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        r = sd_bus_message_read(m, "s", &key);
        if (r >= 0 && strcmp(key, "slot") == 0)
            r = sd_bus_message_read(m, "v", "u", &slot);
        else if (r >= 0 && strcmp(key, "color") == 0)
            r = sd_bus_message_read(m, "v", "u", &color);
        else if (r >= 0 && strcmp(key, "away") == 0)
            r = sd_bus_message_read(m, "v", "b", &away);
        else if (r >= 0)
            r = sd_bus_message_skip(m, "v"); /* a key we do not need, or do not know yet */
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    printf(" %u #%06x%s", (unsigned)slot, (unsigned)color, away ? " (away)" : "");
    return r;
}
```

A QML binding is planned; the `RuyaPlatform` module does not have this interface yet.

## Trying it on your PC

The [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console) runs the console's own code for this, with seats you fill yourself:

```sh
./ruya-platform-mock --scenario scenarios/players.json &
DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS ./my-game &   # it finds the mock where the console's bus would be
./ruya-platform-mock join 3 p3      # somebody sits down in seat 3
./ruya-platform-mock away 1 on      # the controller of seat 1 is gone
./ruya-platform-mock join 2 p4      # another person takes seat 2
./ruya-platform-mock leave 3        # seat 3 is empty
./ruya-platform-mock input off      # the console does not know the seats
```

Try each of them while your game runs, and check that it never stops at seat 1.

## Sources

Written on 2026-12-29 for RUY-2362 against: `api/dbus/org.ruyaos.Platform1.xml` (the Players interface) and `org.ruyaos.Input1.xml`; `docs/specs/00-overview.md` ADR-022 (its amendment "who is playing") and ADR-017; `docs/specs/03-services-and-apps.md` section 4.4 and `docs/specs/06-input.md` section 11.3; `services/ruya-platform/src/players.rs`, `players_dbus.rs`, `input1.rs`, `limits.rs`, `mock.rs` and `src/bin/ruya-platform-conformance/cases/players.rs`; `services/ruya-looks/src/lib.rs`; `man xdg-dbus-proxy` (`NameOwnerChanged`, also tried with the proxy).
