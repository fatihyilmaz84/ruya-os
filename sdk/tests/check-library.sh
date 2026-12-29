#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# check-library.sh, run in sdk/ after `make` (`make test` does): libruya.so exports exactly the calls
# the headers declare; VERSION is written in VERSION and in one line of each header and of csharp/Ruya.cs, and the library's
# names carry it; the library loads with every symbol it needs; and each header compiles and links in
# a C++ program.
set -eu

fail() { echo "check-library: $*" >&2; exit 1; }

version=$(cat VERSION)
echo "$version" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+' || fail "VERSION holds '$version', not one x.y.z"
major=${version%%.*}
library=build/libruya.so.$version
[ -f "$library" ] || fail "no $library"

# ruya-bus.h is what the parts share: no game sees it.
headers=$(ls ruya-*.h | grep -vxF ruya-bus.h)

soname=$(readelf -d "$library" | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p')
[ "$soname" = "libruya.so.$major" ] || fail "the soname is '$soname', VERSION $version wants libruya.so.$major"
# Text that names the version, or another soname, would be a second place to change it.
for header in $headers csharp/Ruya.cs; do # the C# file carries the version as a header does
    line=$(grep -E 'SDK version:' "$header" || true)
    [ "$line" = " * SDK version: $version" ] || fail "$header: its version line must be ' * SDK version: $version', it has '$line'"
done
stray=$(grep -rnIFw --exclude=VERSION --exclude-dir=build --exclude-dir=__pycache__ "$version" . \
    | grep -vE '^\./(ruya-[a-z0-9-]+\.h|csharp/Ruya\.cs):[0-9]+: \* SDK version: ' || true)
[ -z "$stray" ] || fail "write the version only in VERSION and the headers' version lines: $stray"
stray=$(grep -rnIoE --exclude-dir=build --exclude-dir=__pycache__ 'libruya\.so\.[0-9]+' . | grep -v "libruya\.so\.$major\$" || true)
[ -z "$stray" ] || fail "another major than VERSION's: $stray"

# The calls a header declares. The preprocessor drops the comments, which name calls too.
calls_of() {
    text=$(${CC:-cc} -E -P "$1") || fail "$1 does not preprocess"
    echo "$text" | grep -oE '\bruya_[a-z0-9_]+ *\(' | tr -d ' ('
}
declared=
for header in $headers; do
    calls=$(calls_of "$header")
    declared="$declared $calls"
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
# A C++ game: each header alone, and every call it declares linked by its C name.
mkdir -p build/cxx
for header in $headers; do
    program=build/cxx/${header%.h}
    {
        printf '#include "%s"\n' "$header"
        echo 'const void *volatile calls[] = {'
        for call in $(calls_of "$header"); do echo "    reinterpret_cast<const void *>(&$call),"; done
        echo '};'
        echo 'int main() { return calls[0] == nullptr; }'
    } > "$program.cpp"
    ${CXX:-c++} -std=c++17 -Wall -Wextra -Werror -I. -o "$program" "$program.cpp" build/libruya.a \
        || fail "$header does not compile and link as C++"
done

echo "check-library: ok ($(echo "$declared" | wc -l) calls, $version)"
