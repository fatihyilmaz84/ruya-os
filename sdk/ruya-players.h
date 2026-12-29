/* SPDX-License-Identifier: CC0-1.0 */
/*
 * Who is playing, for a game on RuyaOS: up to four people, each with a seat and a colour. Copy
 * ruya-players.{c,h} and ruya-bus.{c,h} into your game, or link libruya. The guide is docs/developers/players.md.
 *
 *     static ruya_players players;                       (all zero; keep it as long as your game runs)
 *
 *     if (ruya_players_update(&players) > 0)             (once per frame)
 *         look_who_changed(&players);                    (compare `person`, below)
 *     for (int i = 0; i < players.count; i++)
 *         draw_player(&players.player[i]);
 *
 * examples/players.c is this as a whole program. There is always somebody: before the console has answered, and
 * where it never will (a PC, Windows), that is one "Player 1"; after an answer the last table stays, also while the
 * console does not answer. So a game needs no other branch.
 *
 * Waiting: never. The library asks the console in a thread of its own, from the first call until your program
 * ends; it takes no signals and never calls you. A plugin that carries this library stays in memory after its
 * dlclose, because of that thread.
 * Threads: any thread may call, each with a ruya_players of its own.
 * On RuyaOS your manifest needs --system-talk-name=org.ruyaos.Platform1; without it you get one "Player 1".
 * RUYA_DEBUG=1 in the environment prints each call to the console and its answer to stderr.
 *
 * Experimental: names may change; your game carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_PLAYERS_H
#define RUYA_PLAYERS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RUYA_PLAYERS_MAX 4

/* Where the players come from. For a debug line: a game draws the players it got, whatever this says. */
#define RUYA_PLAYERS_NOT_YET 0    /* the console has not answered yet */
#define RUYA_PLAYERS_CONSOLE 1    /* the console said so. It stays, also while the console does not answer */
#define RUYA_PLAYERS_NO_CONSOLE 2 /* not on RuyaOS, or on one that cannot say it, or your manifest lacks the permission */

/* Texts are UTF-8 and end with a NUL. */
typedef struct {
    int slot;        /* the seat, 1 to 4: "Player 2", in the player's language. Pad n belongs to slot n */
    int away;        /* 1: this seat has no controller now. Show it; never keep slot 1 from playing because of it */
    uint32_t color;  /* 0xRRGGBB. Two players can have the same one: always show the number too */
    uint32_t person; /* another number: another person MAY sit here now. Compare this, never `slot` alone: when two
                      * people swap between two frames nothing else need change. It is no identity, and somebody who
                      * comes back has another one too: nothing here can recognise them. It counts within
                      * this run of your game, and slots 2 to 4 get new ones also after the console restarted its
                      * service. Slot 1 keeps its number. Never 0 and never given twice: 0 in a table of your own can
                      * say "nobody yet" */
    int shared;      /* planned: 1 when this person shows you their name; `id` and `avatar` are empty while it is 0 */
    char name[68];   /* while `shared` is 0 "Player 2", in English: write your own words from `slot` then */
    char id[36];     /* planned: this person, in your game. No proof of who it is, and never the only key to a save */
    char avatar[68]; /* planned: what you ask the console for their picture with */
    unsigned char reserved[32]; /* 0, for later versions. Do nothing with it */
} ruya_player;

typedef struct {
    uint32_t revision; /* 0 before the first update, then another number after each change */
    int source;        /* RUYA_PLAYERS_... */
    int count;         /* 1 to 4 */
    ruya_player player[RUYA_PLAYERS_MAX]; /* by slot. Slots can have gaps: with 1 and 3 they are player[0] and player[1] */
    unsigned char reserved[20]; /* 0, for later versions. Do nothing with it */
} ruya_players;

/* Call it once per frame. 1: `players` has changed; the first call always says so. 0: it is as it was. Negative:
 *   -ECHILD  in a child process after fork() without exec; `players` keeps what it had, or is one "Player 1"
 *   -EINVAL  `players` is NULL */
int ruya_players_update(ruya_players *players);

#ifdef __cplusplus
}
#endif

#endif
