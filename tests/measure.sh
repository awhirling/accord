#!/bin/sh
# A disposable history with one edited definition and 32 unchanged assets.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 1 ] || [ ! -x "$1" ]; then
    echo "Usage: $0 NATIVE_ACCORD" >&2
    exit 2
fi
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-measure.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
mkdir tree db
project=$("$ac" id)
author=$("$ac" id)
set -- --source code
i=0
while [ "$i" -lt 32 ]; do
    awk -v byte="$i" 'BEGIN {for (n=0; n<1500; n++) printf "%c",byte}' > "tree/asset-$i"
    set -- "$@" --file "asset-$i"
    i=$((i + 1))
done
head=none
i=0
while [ "$i" -lt 32 ]; do
    awk -v version="$i" 'BEGIN {
        print "(apace 0)"
        for (k=1; k<=32; k++)
            printf "(type @%032x (label edit%d_%d) (shape (record (n u8))))\n", k,k,(k==1 ? version : 0)
    }' > tree/code
    snapshot=$("$ac" snapshot db tree "$@")
    "$ac" checkpoint db "$project" "$snapshot" --parent "$head" --event "$("$ac" id)" --author "$author" > receipt
    head=$("$ac" head db "$project")
    i=$((i + 1))
done
"$ac" compact db packed
for store in db packed; do
    printf '\n%s\n' "$store"
    "$ac" usage "$store"
    "$ac" verify-history "$store" "$project" --full > baseline
    test "$("$ac" head "$store" "$project")" = "$head"
    for trial in 1 2 3; do
        time -p "$ac" verify-history "$store" "$project" --full > replay
        cmp baseline replay
        time -p "$ac" verify-history "$store" "$project" > warm
        grep -Fq '"reused":32,"replayed":0' warm
    done
    cat baseline warm
done
