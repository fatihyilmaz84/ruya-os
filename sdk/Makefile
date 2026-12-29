# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
#
# `make` writes build/libruya.so.<VERSION> (soname libruya.so.<major>) and build/libruya.a.
# `make test` needs Linux, a C and a C++ compiler, binutils, Python 3, dbus-daemon and libsystemd.so.0. A game may also copy a part's header
# and source into its own build instead.
.RECIPEPREFIX = >
# The parts: each is ruya-<part>.c and ruya-<part>.h.
PARTS = saves roms players input lifecycle
# The door that the parts above share. A game that copies ruya-roms, ruya-players or ruya-lifecycle copies it too; it is not exported.
INTERNAL = bus

VERSION := $(shell cat VERSION)
SONAME = libruya.so.$(firstword $(subst ., ,$(VERSION)))
B = build
SHARED = $(B)/libruya.so.$(VERSION)

CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -Wall -Wextra
# The tests replace the library's calls by name; a fortified build would call others.
TEST_CFLAGS = $(CFLAGS) -I. -D_GNU_SOURCE -U_FORTIFY_SOURCE

OBJECTS = $(PARTS:%=$(B)/ruya-%.o) $(INTERNAL:%=$(B)/ruya-%.o)
HEADERS = $(PARTS:%=ruya-%.h)

all: $(SHARED) $(B)/libruya.a

$(B):
>mkdir -p $(B)

$(B)/ruya-%.o: ruya-%.c ruya-%.h | $(B)
>$(CC) $(CFLAGS) -fPIC -c -o $@ $<

$(B)/ruya-roms.o $(B)/ruya-players.o $(B)/ruya-lifecycle.o: ruya-bus.h

comma = ,
$(SHARED): $(OBJECTS) ruya.map VERSION
# nodelete: its thread runs until the program ends, so a dlclose must not take the code away.
>$(CC) -shared $(LDFLAGS) -Wl,-z,nodelete -Wl,-soname,$(SONAME) -Wl,--version-script,ruya.map -o $@ $(OBJECTS)
>ln -sf libruya.so.$(VERSION) $(B)/$(SONAME)
>ln -sf $(SONAME) $(B)/libruya.so

$(B)/libruya.a: $(OBJECTS)
>rm -f $@
>$(AR) rcs $@ $(OBJECTS)

# The system calls of ruya-saves.c, each with a wrapper in tests/test-saves.c.
CALLS = open openat mkdirat unlinkat renameat read write fsync close flock fstat fstatat fdopendir readdir closedir

$(B)/saves-under-test.o: ruya-saves.c ruya-saves.h | $(B)
>$(CC) $(CFLAGS) -U_FORTIFY_SOURCE -c -o $@ ruya-saves.c

# The system calls of ruya-input.c, each with a wrapper in tests/test-input.c.
INPUT_CALLS = open fstat ioctl close
$(B)/input-under-test.o: ruya-input.c ruya-input.h | $(B)
>$(CC) $(CFLAGS) -U_FORTIFY_SOURCE -c -o $@ ruya-input.c

$(B)/test-input: tests/test-input.c $(B)/input-under-test.o ruya-input.h
>$(CC) $(TEST_CFLAGS) $(INPUT_CALLS:%=-Wl$(comma)--wrap=%) -o $@ $(filter %.c %.o,$^)

# The guides' examples, linked with the static library.
$(B)/example $(B)/example-roms $(B)/example-players $(B)/example-lifecycle: $(B)/libruya.a $(HEADERS)
$(B)/example: examples/saves.c
>$(CC) $(CFLAGS) -I. -o $@ $< $(B)/libruya.a
$(B)/example-roms: examples/roms.c
>$(CC) $(CFLAGS) -I. -o $@ $< $(B)/libruya.a

$(B)/example-players: examples/players.c
>$(CC) $(CFLAGS) -D_GNU_SOURCE -I. -o $@ $< $(B)/libruya.a

$(B)/example-lifecycle: examples/lifecycle.c
>$(CC) $(CFLAGS) -D_GNU_SOURCE -I. -o $@ $< $(B)/libruya.a

$(B)/test-saves: tests/test-saves.c $(B)/saves-under-test.o ruya-saves.h tests/temp-folder.h
>$(CC) $(TEST_CFLAGS) $(CALLS:%=-Wl$(comma)--wrap=%) -o $@ $(filter %.c %.o,$^)

$(B)/case-tool: tests/case-tool.c $(B)/saves-under-test.o ruya-saves.h
>$(CC) $(TEST_CFLAGS) -o $@ $(filter %.c %.o,$^)

# It includes ruya-roms.c: the folder is internal.
$(B)/test-rom-set: tests/test-rom-set.c ruya-roms.c ruya-roms.h $(B)/ruya-bus.o
>$(CC) $(CFLAGS) -I. -o $@ $< $(B)/ruya-bus.o

$(B)/test-roms-path: tests/test-roms-path.c $(B)/libruya.a ruya-roms.h
>$(CC) $(CFLAGS) -I. -o $@ $< $(B)/libruya.a

$(B)/test-players-alone: tests/test-players-alone.c $(B)/libruya.a ruya-players.h
>$(CC) $(TEST_CFLAGS) -o $@ $< $(B)/libruya.a

$(B)/test-lifecycle-alone: tests/test-lifecycle-alone.c $(B)/libruya.a ruya-lifecycle.h
>$(CC) $(TEST_CFLAGS) -o $@ $< $(B)/libruya.a

# The tests of the parts that use the door, on a private bus (dbus-daemon). SANITIZE=thread or address builds them with
# that sanitizer. tests/door-cases.h stands in for DOOR_CALLS.
SANITIZE =
DOOR_CALLS = dlopen poll clock_gettime read
DOOR_FLAGS = $(CFLAGS) -I. -U_FORTIFY_SOURCE $(SANITIZE:%=-fsanitize=%) $(DOOR_CALLS:%=-Wl$(comma)--wrap=%)
DOOR_TEST = tests/door-cases.h tests/fake-door.h tests/temp-folder.h ruya-bus.c ruya-bus.h
$(B)/test-roms: tests/test-roms.c ruya-roms.c ruya-roms.h $(DOOR_TEST) | $(B) $(B)/roms-plugin.so
>$(CC) $(DOOR_FLAGS) -Wl,--wrap=fstat -o $@ $(filter %.c,$^) -l:libsystemd.so.0

$(B)/test-players: tests/test-players.c ruya-players.c ruya-players.h $(DOOR_TEST) | $(B)
>$(CC) $(DOOR_FLAGS) -o $@ $(filter %.c,$^) -l:libsystemd.so.0

$(B)/test-lifecycle: tests/test-lifecycle.c ruya-lifecycle.c ruya-lifecycle.h $(DOOR_TEST) | $(B)
>$(CC) $(DOOR_FLAGS) -o $@ $(filter %.c,$^) -l:libsystemd.so.0

# A game's plugin with its own copy, linked as a game would: without nodelete.
$(B)/roms-plugin.so: ruya-roms.c ruya-roms.h ruya-bus.c ruya-bus.h | $(B)
>$(CC) $(CFLAGS) $(SANITIZE:%=-fsanitize=%) -fPIC -shared -o $@ $(filter %.c,$^)

# The built library against the headers and VERSION, then each part's own test.
test: all $(B)/example $(B)/example-roms $(B)/test-saves $(B)/case-tool $(B)/test-rom-set $(B)/test-roms-path $(B)/test-roms $(B)/example-players $(B)/test-players-alone $(B)/test-players $(B)/test-input $(B)/example-lifecycle $(B)/test-lifecycle-alone $(B)/test-lifecycle
>CC="$(CC)" CXX="$(CXX)" sh tests/check-library.sh
>sh tests/check-calls.sh $(B)/saves-under-test.o tests/test-saves.c $(CALLS)
>sh tests/check-calls.sh $(B)/input-under-test.o tests/test-input.c $(INPUT_CALLS)
>$(B)/test-saves
>cd $(B) && python3 ../tests/run-cases.py ../../api/saves
>$(B)/test-rom-set
>$(B)/test-roms-path
>$(B)/example-roms VERSION
>$(B)/test-roms
>$(B)/example-players 1
>$(B)/test-players-alone
>$(B)/test-players
>sh tests/stop-example.sh
>$(B)/test-lifecycle-alone
>$(B)/test-lifecycle
>$(B)/test-input tests/seats.txt
>cd $(B) && python3 ../tests/check-test-pads.py

# The parts that compile on Windows, and their tests, to be run there: build/test-roms-path.exe, build/test-players-alone.exe,
# build/test-lifecycle-alone.exe and build/test-input.exe.
MINGW_CC ?= x86_64-w64-mingw32-gcc
windows: | $(B)
>$(MINGW_CC) $(CFLAGS) -I. -static -o $(B)/test-roms-path.exe tests/test-roms-path.c ruya-roms.c ruya-bus.c
>$(MINGW_CC) $(CFLAGS) -I. -static -o $(B)/test-players-alone.exe tests/test-players-alone.c ruya-players.c ruya-bus.c
>$(MINGW_CC) $(CFLAGS) -I. -static -o $(B)/test-lifecycle-alone.exe tests/test-lifecycle-alone.c ruya-lifecycle.c ruya-bus.c
>$(MINGW_CC) $(CFLAGS) -I. -static -o $(B)/test-input.exe tests/test-input.c ruya-input.c

clean:
>rm -rf $(B)

.PHONY: all test windows clean
