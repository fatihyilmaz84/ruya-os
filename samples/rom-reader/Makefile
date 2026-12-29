# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

# The ROM library, built from the SDK. An app of your own has these files beside its own, or links libruya.
SDK ?= ../../sdk

all: rom-reader

# The library loads libsystemd by itself; it is linked here for the covers (sd-bus, in the freedesktop runtime).
rom-reader: src/rom-reader.c src/sha1.c src/sha1.h $(SDK)/ruya-roms.c $(SDK)/ruya-roms.h $(SDK)/ruya-bus.c $(SDK)/ruya-bus.h
>$(CC) $(CFLAGS) -I$(SDK) $(shell pkg-config --cflags libsystemd) -o $@ $(filter %.c,$^) $(shell pkg-config --libs libsystemd)

# The library's calls that the reader does not make: `hash` and the lists.
library-calls: tests/library-calls.c $(SDK)/ruya-roms.c $(SDK)/ruya-roms.h $(SDK)/ruya-bus.c $(SDK)/ruya-bus.h
>$(CC) $(CFLAGS) -I$(SDK) -o $@ $(filter %.c,$^)

# The reader against the developer mock on a private bus, with no service at all and with the player
# saying no, and library-calls against the mock (tests/run.sh). The library's own test, against a door that says what
# the console never does, is the SDK's (`make -C ../../sdk test`).
test: rom-reader library-calls
>sh tests/run.sh

# What an app on libdbus or QtDBus must do for a set of more than 16 files, against the same mock:
# `make test` with both libraries' clients. It needs their development files (Fedora: dbus-devel
# qt6-qtbase-devel gcc-c++; Debian and Ubuntu: libdbus-1-dev qt6-base-dev g++).
bus-libdbus: tests/bus-libdbus.c
>$(CC) $(CFLAGS) $(shell pkg-config --cflags dbus-1) -o $@ $^ $(shell pkg-config --libs dbus-1)

bus-qtdbus: tests/bus-qtdbus.cpp
>$(CXX) -O2 -g -std=c++17 -fPIC -Wall -Wextra $(shell pkg-config --cflags Qt6DBus dbus-1) -o $@ $^ $(shell pkg-config --libs Qt6DBus dbus-1)

test-libraries: rom-reader library-calls bus-libdbus bus-qtdbus
>RUYA_TEST_LIBRARIES=1 sh tests/run.sh

install: rom-reader
>install -Dm755 rom-reader $(DESTDIR)$(PREFIX)/bin/rom-reader

clean:
>rm -f rom-reader library-calls bus-libdbus bus-qtdbus

.PHONY: all test test-libraries install clean
