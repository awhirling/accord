#!/bin/sh
# Build away from an Apace checkout. Retain a working installation across
# a failed rebuild and after the original compiler directory moves.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 1 ] || [ ! -x "$1/lib/process/apace-process" ]; then
    echo "Usage: $0 APACE_TOOLS_DIRECTORY" >&2
    exit 2
fi
kit=$(CDPATH='' cd -P "$1" && pwd)
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-portable.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/standalone" "$work/store" "$work/test kit" "$work/test kit/lib"
cp -R "$kit/lib/process" "$work/test kit/lib/"
cp -R ./accord build.sh ./*.apace src tools "$work/standalone/"
cd "$work"
app=standalone/accord
build=standalone/build.sh
"$build" --tools "test kit"
link=$(readlink standalone/.build/accord)
"$build" --source > expected
mv "test kit" moved
test "$("$app" projects store)" = '[]'
snapshot=$("$app" snapshot store standalone --source store.apace)
"$app" checkout store "$snapshot" copy
cmp standalone/store.apace copy/store.apace
"$build" --source > actual
cmp expected actual

# Fail during compilation after copying the tools, then retry from a
# complete kit. Neither failure may publish a new executable.
mv moved/lib/process/lib/compiler compiler
for source in "test kit" moved; do
    if "$build" --tools "$source" > output 2> error; then exit 1; fi
    test -s error
    test "$(readlink standalone/.build/accord)" = "$link"
    test "$("$app" verify-snapshot store "$snapshot")" = "$snapshot"
done
set -- standalone/.build/build.*
test "$#" = 1
mv compiler moved/lib/process/lib/compiler
"$build" --tools moved
test "$(readlink standalone/.build/accord)" != "$link"
"$build" --source > actual
cmp expected actual
test "$("$app" verify-snapshot store "$snapshot")" = "$snapshot"
echo 'Independent tools build, failed rebuild and local recovery passed.'
