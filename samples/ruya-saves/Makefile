# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
#
# There is nothing to install: a game copies ruya-saves.c and ruya-saves.h and builds them with its
# own files (samples/hello-game and samples/chip8 build them from here). `make test` runs on any
# Linux with a C compiler, binutils and Python 3.
.RECIPEPREFIX = >
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -Wall -Wextra
# The tests replace the library's calls by name; a fortified build would call others.
TEST_CFLAGS = $(CFLAGS) -D_GNU_SOURCE -U_FORTIFY_SOURCE

# The system calls of ruya-saves.c, each with a wrapper in tests/test-saves.c.
CALLS = open openat mkdirat unlinkat renameat read write fsync close flock fstat fstatat fdopendir readdir closedir
comma = ,

all: example

ruya-saves.o: ruya-saves.c ruya-saves.h
>$(CC) $(CFLAGS) -U_FORTIFY_SOURCE -c -o $@ ruya-saves.c

example: example.c ruya-saves.o ruya-saves.h
>$(CC) $(CFLAGS) -o $@ $(filter-out %.h,$^)

test-saves: tests/test-saves.c ruya-saves.o ruya-saves.h tests/temp-folder.h
>$(CC) $(TEST_CFLAGS) $(CALLS:%=-Wl$(comma)--wrap=%) -o $@ $(filter-out %.h,$^)

case-tool: tests/case-tool.c ruya-saves.o ruya-saves.h
>$(CC) $(TEST_CFLAGS) -o $@ $(filter-out %.h,$^)

# The library's own test, then the case files every reader of the format must pass and the guide's
# example.
test: example test-saves case-tool
>sh tests/check-calls.sh ruya-saves.o $(CALLS)
>./test-saves
>python3 tests/run-cases.py ../../api/saves

clean:
>rm -f ruya-saves.o example test-saves case-tool

.PHONY: all test clean
