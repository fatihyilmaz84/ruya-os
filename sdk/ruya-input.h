/* SPDX-License-Identifier: CC0-1.0 */
/*
 * Which player holds a controller, for a game on RuyaOS that more than one person plays. SDL or your engine
 * reads the controllers; this adds the one thing they cannot know. Copy ruya-input.{c,h} into your game, or
 * link libruya. The guide is docs/developers/controller-input.md.
 *
 *     case SDL_EVENT_GAMEPAD_ADDED:
 *         pad = SDL_OpenGamepad(event.gdevice.which);
 *         seat = ruya_input_seat(SDL_GetGamepadPath(pad));       (1 to 4, or 0: not known)
 *
 * Experimental: names may change; your game carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_INPUT_H
#define RUYA_INPUT_H

#ifdef __cplusplus
extern "C" {
#endif

/* The seat of the controller at `path`, as SDL gives it (/dev/input/event7): 1 for player 1, up to 4. 0 when it is
 * not known, which is a normal answer: a PC, a Windows build (also under Proton or Wine on RuyaOS), a controller
 * that has just gone, NULL. Never negative, and errno stays as it was: unlike the other parts it has no errors,
 * since a game can only go on without a seat.
 * Call it once for each controller, right after you opened it, and keep the answer: a controller keeps its seat
 * until it is removed. Not every frame: it opens and closes the device, which can take some milliseconds.
 * The seat is a label, not proof: any program of the player can make a controller that says any seat.
 * Any thread may call; the library keeps nothing. */
int ruya_input_seat(const char *path);

#ifdef __cplusplus
}
#endif

#endif
