# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

# The saves library: this repository's one copy. An emulator of your own has the two files beside its own.
SAVES ?= ../ruya-saves

all: chip8

# SDL3 (the window, the controller, the beep) and sd-bus (libsystemd: the ROM door and the
# lifecycle events), both in the freedesktop runtime.
chip8: src/main.c src/door.c src/chip8.c $(SAVES)/ruya-saves.c $(SAVES)/ask-replace.c
>$(CC) $(CFLAGS) -I$(SAVES) $(shell pkg-config --cflags sdl3 libsystemd) -o $@ $^ $(shell pkg-config --libs sdl3 libsystemd)

# The test ROM is text in the repository (rom/test.ch8.hex) and a binary only here, git-ignored.
hex2bin: tools/hex2bin.c
>$(CC) $(CFLAGS) -o $@ $<

tests/test.ch8: rom/test.ch8.hex hex2bin
>./hex2bin rom/test.ch8.hex $@

# The machine needs no SDL and no bus: its own test, run on any Linux with a C compiler.
test-core: tests/test-core.c src/chip8.c
>$(CC) $(CFLAGS) -o $@ $^

# The player without a screen, and its question about a state it cannot load.
WRAPPED = SDL_Delay SDL_HideCursor SDL_CreateWindowAndRenderer SDL_RenderDebugText SDL_RenderPresent
comma = ,
test-question: tests/test-question.c src/door.c src/chip8.c $(SAVES)/ruya-saves.c $(SAVES)/ask-replace.c
>$(CC) $(CFLAGS) -I$(SAVES) $(shell pkg-config --cflags sdl3 libsystemd) $(WRAPPED:%=-Wl$(comma)--wrap=%) -o $@ $^ $(shell pkg-config --libs sdl3 libsystemd)

# The core's test, its question, then the player against the developer mock on a private bus (tests/run.sh).
test: chip8 test-core test-question tests/test.ch8
>./test-core tests/test.ch8
>./test-question
>sh tests/run.sh

install: chip8
>install -Dm755 chip8 $(DESTDIR)$(PREFIX)/bin/chip8

clean:
>rm -f chip8 test-core test-question hex2bin tests/test.ch8

.PHONY: all test install clean
