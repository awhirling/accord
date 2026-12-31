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

# The managed directory must represent the exact process built above.
# Exercise a nested source edit after moving the kit, without installing it.
"$build" --author canon > assembled
cmp expected assembled
"$build" --author focus px_less --outline > view
base=$(awk 'NR==1 {print $2}' view)
echo '(eq 0 (call px_compare a b))' |
    "$build" --author replace px_less 0 "$base" --out "proposed src"
grep -Fq '(eq 0 (call px_compare a b))' 'proposed src/pack-index.apace'
for file in standalone/src/*.apace; do
    [ "${file##*/}" = pack-index.apace ] || cmp "$file" "proposed src/${file##*/}"
done
if echo "(change $base (set io_arg (label renamed)))" |
    "$build" --author change --out rejected > output 2> error; then exit 1; fi
grep -Fq 'read-only context' error
test ! -e rejected
# The full program still type-checks with the original generated readers.
# Rebuilding them must fail before a renamed input can leave a draft.
if echo "(change $base (set pk_failed (label renamed)))" |
    "$build" --author change --out rejected > output 2> error; then exit 1; fi
grep -Fq 'Expected one definition of pk_failed' error
test ! -e rejected
"$build" --source > actual
cmp expected actual

# A kit without the stream compiler cannot run the standalone tests.
mv moved/lib/process/c compiler-c
if "$build" --tools moved > output 2> error; then exit 1; fi
test "$(readlink standalone/.build/accord)" = "$link"
mv compiler-c moved/lib/process/c

# A failed rebuild after copying the tools must also preserve the release.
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
