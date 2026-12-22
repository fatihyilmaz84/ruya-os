# SPDX-License-Identifier: CC0-1.0
# No tab characters in this repository (scripts/lint-text.ps1): recipes start with '>'.
.RECIPEPREFIX = >
PREFIX ?= /app
CFLAGS ?= -O2 -g
CFLAGS += -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra

all: rom-reader

# sd-bus is libsystemd's D-Bus client (the freedesktop runtime has it).
rom-reader: src/rom-reader.c src/ruya-rom-set.c src/sha1.c
>$(CC) $(CFLAGS) $(shell pkg-config --cflags libsystemd) -o $@ $^ $(shell pkg-config --libs libsystemd)

# The folder helper needs no bus: its own test, then the reader against the developer mock on a
# private bus, with no service at all and with the player saying no (tests/run.sh).
test-rom-set: tests/test-rom-set.c src/ruya-rom-set.c src/sha1.c
>$(CC) $(CFLAGS) -o $@ $^

test: rom-reader test-rom-set
>./test-rom-set
>sh tests/run.sh

# What an app on libdbus or QtDBus must do for a set of more than 16 files, against the same mock:
# `make test` with both libraries' clients. It needs their development files (Fedora: dbus-devel
# qt6-qtbase-devel gcc-c++; Debian and Ubuntu: libdbus-1-dev qt6-base-dev g++).
bus-libdbus: tests/bus-libdbus.c
>$(CC) $(CFLAGS) $(shell pkg-config --cflags dbus-1) -o $@ $^ $(shell pkg-config --libs dbus-1)

bus-qtdbus: tests/bus-qtdbus.cpp
>$(CXX) -O2 -g -std=c++17 -fPIC -Wall -Wextra $(shell pkg-config --cflags Qt6DBus dbus-1) -o $@ $^ $(shell pkg-config --libs Qt6DBus dbus-1)

test-libraries: rom-reader test-rom-set bus-libdbus bus-qtdbus
>./test-rom-set
>RUYA_TEST_LIBRARIES=1 sh tests/run.sh

install: rom-reader
>install -Dm755 rom-reader $(DESTDIR)$(PREFIX)/bin/rom-reader

clean:
>rm -f rom-reader test-rom-set bus-libdbus bus-qtdbus

.PHONY: all test test-libraries install clean
