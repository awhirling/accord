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

for unit in store graph compare history; do
    # apace-author format starts each top-level list in column one.
    awk '
        /^\(/ && length(record) { print record; record = "" }
        NF { $1 = $1; record = record (length(record) ? " " : "") $0 }
        END { print record }
    ' "$here/$unit.apace" > "$tmp/program"
    if ! "$1" < "$tmp/program" > "$tmp/output" 2> "$tmp/error"; then
        echo "Compiler B rejected $unit. Diagnostic bytes follow." >&2
        od -An -tu1 "$tmp/error" >&2
        exit 1
    fi
    case $(uname -s)-$(uname -m) in
        Darwin-arm64)
            mv "$tmp/output" "$tmp/$unit.o"
            xcrun clang -arch arm64 -mmacosx-version-min=11.0 -Wl,-adhoc_codesign "$tmp/$unit.o" -o "$tmp/$unit"
            codesign --verify --strict "$tmp/$unit" ;;
        Linux-x86_64) mv "$tmp/output" "$tmp/$unit" ;;
        *) echo "Use Apple silicon or Linux x86-64 with native compiler B." >&2; exit 1 ;;
    esac
done
chmod 700 "$tmp/graph" "$tmp/store" "$tmp/compare" "$tmp/history"
# A new rule set must never inherit decisions from an older verifier.
printf 'K\000' > "$tmp/profile"
for file in "$tmp/graph" "$tmp/history" "$tmp/store" "$here/build.sh" \
    "$here/host.c" "$here/host.h" "$here/record.c" "$here/record.h" \
    "$here/snapshot.c" "$here/snapshot.h" "$here/files.c" \
    "$here/catalog.c" "$here/catalog.h" "$here/history.c" \
    "$here/verification.c" "$here/verification.h"; do
    printf '%s\n' "$(wc -c < "$file")" >> "$tmp/profile"
    cat "$file" >> "$tmp/profile"
done
profile=$("$tmp/store" < "$tmp/profile")
mkdir -p "$out/verified"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror "$here/host.c" "$here/snapshot.c" \
    "-DACCORD_PROFILE=\"$profile\"" "$here/verification.c" \
    "$here/record.c" "$here/catalog.c" "$here/history.c" \
    "$here/compare.c" "$here/files.c" -o "$tmp/host"
chmod 700 "$tmp/host"
mv "$tmp/history" "$out/history"
mv "$tmp/compare" "$out/compare"
mv "$tmp/graph" "$out/graph"
mv "$tmp/store" "$out/store"
mv "$tmp/host" "$out/host"
echo 'Built Accord.'
