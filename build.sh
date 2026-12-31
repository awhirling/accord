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
    if [ ! -x "$tools/apace-process" ] || [ ! -f "$tools/c" ] || [ ! -x "$tools/c" ]; then
        echo 'Pass the tools directory created by Apace’s .build/build-tools.' >&2
        exit 2
    fi
elif [ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -f "$1" ] && [ -x "$1" ]; then
    case $1 in /*) compiler=$1 ;; *) compiler=$PWD/$1 ;; esac
    apace=${2:-"$here/../apace"}
    if [ ! -x "$apace/.build/build-process" ]; then
        echo 'Pass an Apace checkout with .build/build-process as the second argument.' >&2
        exit 2
    fi
else
    echo "Usage: $0 PATH_TO_COMPILER_C [APACE_CHECKOUT] | --tools DIRECTORY | --source | --readable | --author COMMAND ..." >&2
    exit 2
fi
out=$here/.build
mkdir -p "$out"
if [ -d "$out/accord" ]; then echo 'Expected .build/accord to be an executable.' >&2; exit 1; fi
release=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$release"' EXIT
trap 'exit 1' HUP INT TERM
if [ "$1" = --tools ]; then
    # Keep the two C compilers together. Leave the author installation
    # and the issuer's task records in place.
    cp -R "$tools" "$release/target"
else
    (CDPATH='' cd -P "$apace" && .build/build-process "$compiler" "$release/target")
fi
"$here/tools/compile.sh" "$release/target" "$release/app"
ln -s "${release##*/}/app/accord" "$release/current"
trap - EXIT
mv -f "$release/current" "$out/accord"
echo 'Built Accord.'
