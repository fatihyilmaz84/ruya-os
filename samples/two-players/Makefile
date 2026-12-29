# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -Wall -Wextra

# The parts of the SDK it uses. A game of your own has these files beside its own, or links libruya.
SDK ?= ../../sdk
PARTS = $(SDK)/ruya-input.c $(SDK)/ruya-players.c $(SDK)/ruya-bus.c
HEADERS = $(SDK)/ruya-input.h $(SDK)/ruya-players.h
CFLAGS += -I$(SDK) $(shell pkg-config --cflags sdl3)
LIBS = $(shell pkg-config --libs sdl3)

all: two-players

two-players: src/main.c $(PARTS) $(HEADERS) $(SDK)/ruya-bus.h
>$(CC) $(CFLAGS) -o $@ $(filter %.c,$^) $(LIBS)

# The whole program without a screen, with controllers that SDL makes itself (tests/test-players.c). It is built from
# the source without the library: the test says which seat each controller has and who sits where.
test-window: tests/test-players.c src/main.c $(HEADERS)
>$(CC) $(CFLAGS) -D_GNU_SOURCE -Wl,--wrap=SDL_Delay -Wl,--wrap=SDL_OpenGamepad -Wl,--wrap=SDL_RenderDebugText -Wl,--wrap=SDL_RenderDebugTextFormat -o test-players $< $(LIBS)
>./test-players
>rm -f test-players

# That, and then the real library: the game with no service at all, and against the developer mock on a private bus
# (tests/run.sh).
test: test-window two-players
>sh tests/run.sh

install: two-players
>install -Dm755 two-players $(DESTDIR)$(PREFIX)/bin/two-players
>install -Dm644 data/org.example.TwoPlayers.desktop $(DESTDIR)$(PREFIX)/share/applications/org.example.TwoPlayers.desktop
>install -Dm644 data/org.example.TwoPlayers.metainfo.xml $(DESTDIR)$(PREFIX)/share/metainfo/org.example.TwoPlayers.metainfo.xml
>install -Dm644 data/org.example.TwoPlayers.svg $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/org.example.TwoPlayers.svg

clean:
>rm -f two-players test-players

.PHONY: all test test-window install clean
