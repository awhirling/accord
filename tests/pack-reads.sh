#!/bin/sh
# Record each read of either pack descriptor in a separate, instrumented build.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 3 ] || [ ! -x "$1/apace-process" ] || [ ! -f "$2" ] || [ ! -x "$3" ]; then
    echo "Usage: $0 PROCESS_TOOLS CANONICAL_SOURCE ACCORD" >&2
    exit 2
fi
tools=$1 source=$2
case $3 in /*) ac=$3 ;; *) ac=$PWD/$3 ;; esac
export APACE_AUTHOR_BUILD="$tools/lib"
author=$tools/lib/apace-author
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-reads.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
tmp=$(CDPATH='' cd -P "$tmp" && pwd)
mkdir "$tmp/cache"
"$author" focus "$source" io_read > "$tmp/focus"
root=$(printf %s "$tmp/cache" | "$author" bytes 8192)
{
    printf '(change %s (set ac_cache_root (body %s))\n' "$(awk 'NR==1{print $2}' "$tmp/focus")" "$root"
    cat "$(dirname "$0")/pack-reads.edit"
    echo ')'
} | "$author" change "$source" > "$tmp/reader.apace"
"$tools/apace-process" --canonical "$tmp/reader.apace" "$tmp/reader"
tests=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
cd "$tmp"
project=$("$ac" id)
author_id=$("$ac" id)
mkdir tree loose
idx=db/objects/.pack-index
data=db/objects/.pack-data

# A traced command must return the same answer as the installed executable.
# Count returned bytes, including the 16-byte header read before opening data.
measure() {
    "$tmp/reader" "$@" > out 2> reads
    cmp expected out
    od -An -v -tu4 reads | awk '
        NF%2 {exit 1}
        {for(i=1;i<=NF;i+=2){
            if(($i<1 || $i>3) || $(i+1)>8192) exit 1
            bytes[$i]+=$(i+1)
        }}
        END{print bytes[1]+0,bytes[2]+0,bytes[3]+0}' > totals
    read ix payload other < totals
    test "$ix" -ge 16
}
small() {
    test "$ix" -lt "$index_size" && test "$payload" -gt 0 && test "$payload" -lt 8192 || {
        echo "Unexpected warm read of $ix index bytes and $payload data bytes." >&2
        exit 1
    }
}
scanned() {
    test "$ix" -ge "$index_size" && test "$payload" -ge "$data_size" || exit 1
}
save() {
    "$ac" checkpoint loose "$project" "$1" --parent "$2" --author "$author_id" --event "$("$ac" id)" > saved
    head=$("$ac" head loose "$project")
}
# The second revision leaves an old attachment that a head lookup need not read.
dd if=/dev/zero of=tree/old bs=1048576 count=1 2>/dev/null
save "$("$ac" snapshot loose tree --file old)" none
empty=$("$ac" snapshot loose tree)
save "$empty" "$head"
"$ac" compact loose db
index_size=$(wc -c < "$idx")
data_size=$(wc -c < "$data")
printf '%s\n' "$head" > expected
measure head db "$project"
test "$payload" -ge 1048576
measure head db "$project"
small
# The only other io_read calls in this fixture load the private index.
# Verify the byte budget independently of the pack size and public counts.
cache_size=$(wc -c < "$(find cache -type f -size +0c)")
test "$other" -eq "$cache_size" || {
    echo "Read $other other bytes. Expected $cache_size for the private index." >&2
    exit 1
}
echo "Cached head read $ix pack index bytes, $payload payload bytes and $other private index bytes."
"$ac" verify-history db "$project" --full > expected
measure verify-history db "$project" --full
test "$payload" -ge 1048576
"$ac" verify-history db "$project" > expected
measure verify-history db "$project"
small

# Replace each file with identical bytes, sizes, permissions and mtimes.
# Rebuild on the changed identity, then use the new binding.
for file in "$idx" "$data"; do
    cp -p "$file" replacement
    mv -f replacement "$file"
    measure verify-history db "$project"
    test "$payload" -ge 1048576
    measure verify-history db "$project"
    small
done

# A writable file or an extra hard link requires checking bytes on every read.
chmod 600 "$data"
measure verify-history db "$project"
measure verify-history db "$project"
scanned
chmod 400 "$data"
ln "$idx" link
rm -rf cache
mkdir cache
printf '%s\n' "$head" > expected
measure head db "$project"
measure head db "$project"
scanned
rm link

# A small project in a pack with large unrelated objects used to exceed the
# digest budget. It must never have to stream the unrelated attachment.
# Each payload must fit the 1 MiB pack limit. Use different bytes throughout
# so no pair can be stored as a small difference.
for byte in a b c d e f g h; do
    tr "\000" "$byte" < tree/old > tree/unrelated
    "$ac" put loose tree/unrelated > /dev/null
done
mv db previous
"$ac" compact loose db
test "$(wc -c < "$data")" -gt 8388608
index_size=$(wc -c < "$idx")
measure head db "$project"
test "$payload" -lt 2097152
measure head db "$project"
small

# A new revision outside the pack needs the parent, but the historical
# attachment and unrelated packed objects should still stay unread.
printf 'new file\n' > tree/new
fresh=$("$ac" snapshot db tree --file new)
event=$("$ac" id)
"$ac" checkpoint db "$project" "$fresh" --parent "$head" --author "$author_id" --event "$event" > saved
"$ac" head db "$project" > expected
measure head db "$project"
test "$payload" -lt 8192
"$ac" verify-history db "$project" > expected
measure verify-history db "$project"
test "$payload" -lt 8192
"$ac" verify-history db "$project" --full > expected
measure verify-history db "$project" --full
test "$payload" -ge 1048576
echo 'Pack read budgets, newer loose saves, full checks, file replacement and byte fallback passed.'

# The small index above fits on a single page. Use an older receipt and a
# log crossing 2,047 unchanged saves to force reads far away from the head.
mkdir paged
cd paged
. "$tests/packed-fixture.sh"
mv db source-store
mv packed db
"$ac" verify-history db "$project" --full > expected
measure verify-history db "$project" --full
set -- "$tmp/cache/p${project#@}"-*/*
test "$#" = 1 && test -s "$1" || exit 1
index=$1
cp "$index" good
cache_size=$(wc -c < good)
test "$cache_size" -gt 40960
bounded() {
    "$ac" "$@" > expected
    measure "$@"
    test "$other" -gt 0 && test "$other" -le "$budget" || {
        echo "$1 read $other private bytes with a $budget byte budget." >&2
        exit 1
    }
}
budget=8192
bounded head db "$project"
echo "Paged head read $other of $cache_size private index bytes."
bounded verify-history db "$project"
bounded log db "$project" --limit 1
bounded receipts db "$project" --limit 4
budget=20480
first_id=$(printf '@%032d' 1)
bounded receipt db "$project" "$first_id"
bounded resolve db "$project" "$root"
bounded receipts db "$project" --before "$(printf '@%032d' 3)" --limit 2

# A damaged, unused locator does not affect a head lookup. A longer log
# needs this page. Recover before printing the opening bracket or any rows.
# One header, two tables of 17 rows, no definitions and one ID bucket row.
damage_row() {
    printf '\377\377\377\377' | dd of="$index" bs=1 seek="$(($1 * 512))" conv=notrunc 2>/dev/null
    if cmp -s good "$index"; then exit 1; fi
}
damage_row 36
budget=8192
bounded head db "$project"
if cmp -s good "$index"; then exit 1; fi
cp expected-log expected
measure log db "$project" --limit 2
cmp good "$index"
damage_row 36
"$ac" receipt db "$project" "$first_id" > expected
measure receipt db "$project" "$first_id"
cmp good "$index"

# An exact retry may need a damaged ID bucket or event locator. Replaying
# from the marker must find the original receipt without adding an event.
for row in 35 36; do
    damage_row "$row"
    "$ac" receipt db "$project" "$first_id" > expected
    measure checkpoint db "$project" "$empty" --parent none --author "$author" --event "$first_id"
    cmp good "$index"
done
# The checksum page itself must also match the published root.
dd if=/dev/zero of="$index" bs=1 count=32 seek="$((cache_size - 32))" conv=notrunc 2>/dev/null
cp expected-head expected
measure head db "$project"
cmp good "$index"
bounded verify-history db "$project"
echo 'Paged verification, log, receipt, retry and checksum recovery passed.'
