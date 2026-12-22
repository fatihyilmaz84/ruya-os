#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# `make test` (after test-rom-set): rom-reader with no Platform service at all, then against the
# developer mock (ruya-platform-mock), on a private bus that dbus-run-session starts and ends, with
# the fd limit of the console's bus (bus.conf; a plain dbus-daemon passes 16 fds in one message). The
# mock is $RUYA_PLATFORM_MOCK, else the one cargo built in this repository:
#     (cd services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
mock=${RUYA_PLATFORM_MOCK:-${CARGO_TARGET_DIR:-$repo/services/target}/debug/ruya-platform-mock}

fail() {
    echo "rom-reader test: FAILED: $*" >&2
    exit 1
}

[ -x "$mock" ] || fail "no Platform mock at $mock: build it with \
'(cd services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)' or set RUYA_PLATFORM_MOCK"
command -v dbus-run-session >/dev/null 2>&1 || fail "dbus-run-session not found \
(Fedora: dnf install dbus-daemon; Debian and Ubuntu: apt install dbus-daemon)"

exec dbus-run-session --config-file="$here/tests/bus.conf" -- sh "$here/tests/session.sh" "$here" "$mock"
