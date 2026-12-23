# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

# The saves library: this repository's one copy. A game of your own has the two files beside its own.
SAVES ?= ../ruya-saves
CFLAGS += -I$(SAVES)

all: hello-game

hello-game: src/main.c src/game.c $(SAVES)/ruya-saves.c $(SAVES)/ask-replace.c
>$(CC) $(CFLAGS) $(shell pkg-config --cflags sdl3) -o $@ $^ $(shell pkg-config --libs sdl3) -lm

# The rules and the save need no SDL: this runs on any Linux with a C compiler.
test: tests/test_game.c src/game.c $(SAVES)/ruya-saves.c
>$(CC) $(CFLAGS) -o test_game $^ -lm
>./test_game
>rm -f test_game

# The whole game without a screen, and its question about a save it cannot load. Needs SDL 3.
WRAPPED = SDL_Delay SDL_HideCursor SDL_CreateWindowAndRenderer SDL_RenderDebugText SDL_RenderPresent
comma = ,
test-window: tests/test_question.c src/game.c $(SAVES)/ruya-saves.c $(SAVES)/ask-replace.c
>$(CC) $(CFLAGS) $(shell pkg-config --cflags sdl3) $(WRAPPED:%=-Wl$(comma)--wrap=%) -o test_question $^ $(shell pkg-config --libs sdl3) -lm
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
