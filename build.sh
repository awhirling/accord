#!/bin/sh
# Publish a complete installation in one rename. A failed build leaves the
# previous application and its verification cache usable.
set -eu
umask 077
export LC_ALL=C
here=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
case ${1:-}:$# in
    --author:*|--source:1|--readable:1)
        tools=$("$here/tools/installed.sh")
        exec "$here/tools/compile.sh" "$tools" "$@" ;;
esac
if [ "$#" = 2 ] && [ "$1" = --tools ] && [ -n "$2" ]; then
    case $2 in /*) tools=$2/lib/process ;; *) tools=$PWD/$2/lib/process ;; esac
    if [ ! -x "$tools/apace-process" ] || [ ! -f "$tools/b" ] || [ ! -x "$tools/b" ]; then
        echo 'Pass the tools directory printed by Apace’s apps/build.sh.' >&2
        exit 2
    fi
elif [ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -f "$1" ] && [ -x "$1" ]; then
    apace=${2:-"$here/../apace"}
    if [ ! -x "$apace/compiler/process/build.sh" ]; then
        echo 'Pass an Apace checkout with compiler/process/build.sh as the second argument.' >&2
        exit 2
    fi
else
    echo "Usage: $0 PATH_TO_COMPILER_B [APACE_CHECKOUT] | --tools DIRECTORY | --source | --readable | --author COMMAND ..." >&2
    exit 2
fi
out=$here/.build
mkdir -p "$out"
if [ -d "$out/accord" ]; then echo 'Expected .build/accord to be an executable.' >&2; exit 1; fi
release=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$release"' EXIT
trap 'exit 1' HUP INT TERM
if [ "$1" = --tools ]; then
    # Keep the process compiler and its ordinary B together. Do not copy
    # the author installation or any of the issuer's task records.
    cp -R "$tools" "$release/target"
else
    "$apace/compiler/process/build.sh" "$1" "$release/target"
    cp "$1" "$release/target/b"
fi
"$here/tools/compile.sh" "$release/target" "$release/app"
ln -s "${release##*/}/app/accord" "$release/current"
trap - EXIT
mv -f "$release/current" "$out/accord"
echo 'Built Accord.'
