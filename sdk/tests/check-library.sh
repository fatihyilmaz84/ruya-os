#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# check-library.sh, run in sdk/ after `make` (`make test` does): libruya.so exports exactly the calls
# the headers declare, VERSION is written in one place and the library's names carry it, and the
# library loads with every symbol it needs.
set -eu

fail() { echo "check-library: $*" >&2; exit 1; }

version=$(cat VERSION)
echo "$version" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+' || fail "VERSION holds '$version', not one x.y.z"
major=${version%%.*}
library=build/libruya.so.$version
[ -f "$library" ] || fail "no $library"

soname=$(readelf -d "$library" | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p')
[ "$soname" = "libruya.so.$major" ] || fail "the soname is '$soname', VERSION $version wants libruya.so.$major"
# Text that names the version, or another soname, would be a second place to change it.
stray=$(grep -rnIFw --exclude=VERSION --exclude-dir=build --exclude-dir=__pycache__ "$version" . || true)
[ -z "$stray" ] || fail "write the version only in VERSION: $stray"
stray=$(grep -rnIoE --exclude-dir=build --exclude-dir=__pycache__ 'libruya\.so\.[0-9]+' . | grep -v "libruya\.so\.$major\$" || true)
[ -z "$stray" ] || fail "another major than VERSION's: $stray"

# The preprocessor drops the comments, which name calls too.
declared=
for header in ruya-*.h; do
    text=$(${CC:-cc} -E -P "$header") || fail "$header does not preprocess"
    declared="$declared $(echo "$text" | grep -oE '\bruya_[a-z0-9_]+ *\(' | tr -d ' (')"
done
declared=$(printf '%s\n' $declared | sort -u)
exported=$(nm -D --defined-only "$library" | awk '{ sub(/@.*/, "", $NF); print $NF }' | sort -u)
[ -n "$declared" ] && [ "$declared" = "$exported" ] || fail "the headers declare
$declared
and $library exports
$exported"

python3 -c 'import ctypes, os, sys
library = ctypes.CDLL(sys.argv[1], mode=os.RTLD_NOW)
for name in sys.argv[2:]:
    getattr(library, name)' "./$library" $declared || fail "$library does not load"
echo "check-library: ok ($(echo "$declared" | wc -l) calls, $version)"
