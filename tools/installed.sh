#!/bin/sh
# Locate the toolchain paired with the selected executable for tests or editing.
set -eu
base=$(CDPATH='' cd -P "$(dirname "$0")/.." && pwd)/.build
link=$(readlink "$base/accord") || link=
case $link in
    build.????????/app/accord)
        tools=$base/${link%/app/accord}/target
        if [ -x "$tools/apace-process" ]; then printf '%s\n' "$tools"; exit 0; fi ;;
esac
echo 'Build Accord first with ./build.sh --tools DIRECTORY or ./build.sh PATH_TO_COMPILER_C [APACE_CHECKOUT]' >&2
exit 1
