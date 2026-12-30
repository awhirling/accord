#!/bin/sh
# Compile the checked-in, formatted Apace source with a native compiler B.
set -eu
umask 077
export LC_ALL=C
if [ "$#" -ne 1 ] || [ ! -f "$1" ] || [ ! -x "$1" ]; then
    echo "Usage: $0 PATH_TO_COMPILER_B" >&2
    exit 2
fi
here=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
out="$here/.build"
mkdir -p "$out"
tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# apace-author format starts each top-level list in column one.
awk '
    /^\(/ && length(record) { print record; record = "" }
    NF { $1 = $1; record = record (length(record) ? " " : "") $0 }
    END { print record }
' "$here/store.apace" > "$tmp/program"
if ! "$1" < "$tmp/program" > "$tmp/output" 2> "$tmp/error"; then
    echo 'Compiler B rejected the object store. Diagnostic bytes follow.' >&2
    od -An -tu1 "$tmp/error" >&2
    exit 1
fi
case $(uname -s)-$(uname -m) in
    Darwin-arm64)
        mv "$tmp/output" "$tmp/store.o"
        xcrun clang -arch arm64 -mmacosx-version-min=11.0 -Wl,-adhoc_codesign "$tmp/store.o" -o "$tmp/store"
        codesign --verify --strict "$tmp/store" ;;
    Linux-x86_64) mv "$tmp/output" "$tmp/store" ;;
    *) echo "Use Apple silicon or Linux x86-64 with native compiler B." >&2; exit 1 ;;
esac
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror "$here/host.c" -o "$tmp/host"
chmod 700 "$tmp/store" "$tmp/host"
mv "$tmp/store" "$out/store"
mv "$tmp/host" "$out/host"
echo 'Built Accord.'
