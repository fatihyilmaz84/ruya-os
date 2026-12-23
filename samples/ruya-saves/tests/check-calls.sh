#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# check-calls.sh <ruya-saves.o> <name>...: every function the library calls is one of the <name>s (the
# Makefile links each to a wrapper in tests/test-saves.c, so the test can kill and fail it) or one that
# never changes or reads a file. A new system call without a wrapper fails here.
set -eu

object=$1
shift
harmless="calloc free getenv malloc memcmp memcpy memmove memset qsort realloc snprintf strchr strcmp strcpy strdup
strlen strncmp strspn strstr strtoull time vsnprintf __errno_location __isoc23_strtoull __stack_chk_fail
_GLOBAL_OFFSET_TABLE_"
calls=$(nm -u "$object" | awk '{ sub(/@.*/, "", $NF); print $NF }')
[ -n "$calls" ] || { echo "check-calls: nm lists no call of $object" >&2; exit 1; }
bad=
for name in $calls; do
    # shellcheck disable=SC2086
    case " $* $(echo $harmless) " in
    *" $name "*) ;;
    *) bad="$bad $name" ;;
    esac
done
[ -z "$bad" ] || { echo "check-calls: ruya-saves.c calls$bad: wrap it in tests/test-saves.c, or list it here" >&2; exit 1; }
echo "check-calls: ok"
