# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

# The saves library, built from the SDK. An emulator of your own has its two files beside its own, or
# links libruya. ../common holds what two samples share and is not part of the SDK.
SDK ?= ../../sdk
COMMON ?= ../common

all: chip8

# SDL3 (the window, the controller, the beep) and sd-bus (libsystemd: the ROM door and the
# lifecycle events), both in the freedesktop runtime.
HEADERS = src/door.h src/chip8.h $(SDK)/ruya-saves.h $(COMMON)/ask-replace.h
chip8: src/main.c src/door.c src/chip8.c $(SDK)/ruya-saves.c $(COMMON)/ask-replace.c $(HEADERS)
>$(CC) $(CFLAGS) -I$(SDK) -I$(COMMON) $(shell pkg-config --cflags sdl3 libsystemd) -o $@ $(filter %.c,$^) $(shell pkg-config --libs sdl3 libsystemd)

# The test ROM is text in the repository (rom/test.ch8.hex) and a binary only here, git-ignored.
hex2bin: tools/hex2bin.c
>$(CC) $(CFLAGS) -o $@ $<

tests/test.ch8: rom/test.ch8.hex hex2bin
>./hex2bin rom/test.ch8.hex $@

# The machine needs no SDL and no bus: its own test, run on any Linux with a C compiler.
test-core: tests/test-core.c src/chip8.c src/chip8.h
>$(CC) $(CFLAGS) -o $@ $(filter %.c,$^)

# The player without a screen, and its question about a state it cannot load. Its test includes src/main.c.
WRAPPED = open SDL_Delay SDL_PollEvent SDL_HideCursor SDL_CreateWindowAndRenderer SDL_RenderDebugText SDL_RenderPresent
comma = ,
QUESTION = tests/test-question.c src/door.c src/chip8.c $(SDK)/ruya-saves.c $(COMMON)/ask-replace.c
test-question: $(QUESTION) src/main.c $(HEADERS) $(COMMON)/drive-question.h $(SDK)/tests/temp-folder.h
>$(CC) $(CFLAGS) -D_GNU_SOURCE -U_FORTIFY_SOURCE -I$(SDK) -I$(COMMON) $(shell pkg-config --cflags sdl3 libsystemd) $(WRAPPED:%=-Wl$(comma)--wrap=%) -o $@ $(QUESTION) $(shell pkg-config --libs sdl3 libsystemd)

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
