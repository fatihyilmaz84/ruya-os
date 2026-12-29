#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# check-calls.sh <a part's .o> <its test> <name>...: every function the part calls is one of the <name>s (the
# Makefile links each to a wrapper in that test, so the test can answer it, fail it or end the process there) or
# one that never changes or reads a file. A new system call without a wrapper fails here.
set -eu

object=$1
test=$2
shift 2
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
[ -z "$bad" ] || { echo "check-calls: $object calls$bad: wrap it in $test, or list it here" >&2; exit 1; }
echo "check-calls: $object ok"
