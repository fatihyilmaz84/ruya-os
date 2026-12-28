# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

# The saves library, built from the SDK. A game of your own has its two files beside its own, or links
# libruya. ../common holds what two samples share and is not part of the SDK.
SDK ?= ../../sdk
COMMON ?= ../common
CFLAGS += -I$(SDK) -I$(COMMON)

all: hello-game

hello-game: src/main.c src/game.c $(SDK)/ruya-saves.c $(COMMON)/ask-replace.c src/game.h $(SDK)/ruya-saves.h $(COMMON)/ask-replace.h
>$(CC) $(CFLAGS) $(shell pkg-config --cflags sdl3) -o $@ $(filter %.c,$^) $(shell pkg-config --libs sdl3) -lm

# Both tests are built anew each time. They replace calls by name; a fortified build would call others.
comma = ,
TEST_CFLAGS = $(CFLAGS) -D_GNU_SOURCE -U_FORTIFY_SOURCE -Wl$(comma)--wrap=open

# The rules and the save need no SDL: this runs on any Linux with a C compiler.
test: tests/test_game.c src/game.c $(SDK)/ruya-saves.c
>$(CC) $(TEST_CFLAGS) -o test_game $^ -lm
>./test_game
>rm -f test_game

# The whole game without a screen, and its question about a save it cannot load. Needs SDL 3.
WRAPPED = SDL_Delay SDL_PollEvent SDL_HideCursor SDL_CreateWindowAndRenderer SDL_RenderDebugText SDL_RenderPresent
test-window: tests/test_question.c src/game.c $(SDK)/ruya-saves.c $(COMMON)/ask-replace.c
>$(CC) $(TEST_CFLAGS) $(shell pkg-config --cflags sdl3) $(WRAPPED:%=-Wl$(comma)--wrap=%) -o test_question $^ $(shell pkg-config --libs sdl3) -lm
>./test_question
>rm -f test_question

install: hello-game
>install -Dm755 hello-game $(DESTDIR)$(PREFIX)/bin/hello-game
>install -Dm644 data/org.example.HelloGame.desktop $(DESTDIR)$(PREFIX)/share/applications/org.example.HelloGame.desktop
>install -Dm644 data/org.example.HelloGame.metainfo.xml $(DESTDIR)$(PREFIX)/share/metainfo/org.example.HelloGame.metainfo.xml
>install -Dm644 data/org.example.HelloGame.png $(DESTDIR)$(PREFIX)/share/icons/hicolor/512x512/apps/org.example.HelloGame.png
>install -Dm644 data/org.example.HelloGame.svg $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/org.example.HelloGame.svg

clean:
>rm -f hello-game test_game test_question

.PHONY: all test test-window install clean
