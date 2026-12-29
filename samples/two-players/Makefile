# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -Wall -Wextra

# The input library, built from the SDK. A game of your own has its two files beside its own, or links libruya.
SDK ?= ../../sdk
CFLAGS += -I$(SDK) $(shell pkg-config --cflags sdl3)
LIBS = $(shell pkg-config --libs sdl3)

all: two-players

two-players: src/main.c $(SDK)/ruya-input.c $(SDK)/ruya-input.h
>$(CC) $(CFLAGS) -o $@ $(filter %.c,$^) $(LIBS)

# The whole program without a screen, with controllers that SDL makes itself (tests/test-players.c). It is built from
# the source without the library: the test says which seat each controller has.
test: tests/test-players.c src/main.c $(SDK)/ruya-input.h two-players
>$(CC) $(CFLAGS) -D_GNU_SOURCE -Wl,--wrap=SDL_Delay -Wl,--wrap=SDL_RenderDebugText -Wl,--wrap=SDL_RenderDebugTextFormat -o test-players $< $(LIBS)
>./test-players
>rm -f test-players

install: two-players
>install -Dm755 two-players $(DESTDIR)$(PREFIX)/bin/two-players

clean:
>rm -f two-players test-players

.PHONY: all test install clean
