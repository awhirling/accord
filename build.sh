#!/bin/sh
# Publish a complete installation in one rename. A failed build leaves the
# previous application and its verification cache usable.
set -eu
umask 077
export LC_ALL=C
here=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
if [ "$#" = 1 ] && { [ "$1" = --source ] || [ "$1" = --readable ]; }; then
    tools=$("$here/tools/installed.sh")
    exec "$here/tools/compile.sh" "$tools" "$1"
fi
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || [ ! -f "$1" ] || [ ! -x "$1" ]; then
    echo "Usage: $0 PATH_TO_COMPILER_B [APACE_CHECKOUT] | --source | --readable" >&2
    exit 2
fi
apace=${2:-"$here/../apace"}
if [ ! -x "$apace/compiler/process/build.sh" ]; then
    echo 'Pass an Apace checkout with compiler/process/build.sh as the second argument.' >&2
    exit 2
fi
out=$here/.build
mkdir -p "$out"
if [ -d "$out/accord" ]; then echo 'Expected .build/accord to be an executable.' >&2; exit 1; fi
release=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$release"' EXIT
trap 'exit 1' HUP INT TERM
"$apace/compiler/process/build.sh" "$1" "$release/target"
"$here/tools/compile.sh" "$release/target" "$release/app"
# Keep ordinary compiler B for the standalone store protocol tests.
cp "$1" "$release/target/b"
ln -s "${release##*/}/app/accord" "$release/current"
trap - EXIT
mv -f "$release/current" "$out/accord"
echo 'Built Accord.'
