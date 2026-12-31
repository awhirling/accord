#!/bin/sh
# Count the event records expanded for replay in an isolated, instrumented build.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 4 ] || [ ! -x "$1/apace-process" ] || [ ! -f "$2" ] || [ ! -x "$3" ] || [ ! -f "$4" ]; then
    echo "Usage: $0 PROCESS_TOOLS CANONICAL_SOURCE ACCORD FLIP_FIXTURE" >&2
    exit 2
fi
tools=$1
source=$2
ac=$3
export APACE_AUTHOR_BUILD="$tools/lib"
author=$tools/lib/apace-author
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-resume.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
tmp=$(CDPATH='' cd -P "$tmp" && pwd)
cache=$tmp/cache
probe=$tmp/probe
mkdir "$cache" "$tmp/tree" "$tmp/loose"
cp "$4" "$tmp/tree/module"
"$author" focus "$source" hist_read_event > "$tmp/focus"
root=$(printf %s "$cache" | "$author" bytes 8192)
{
    printf '(change %s (set ac_cache_root (body %s))\n' "$(awk 'NR==1{print $2}' "$tmp/focus")" "$root"
    awk '
        $4=="hist_read_event)" {
            body=substr($0,index($0,"(body "))
            if (gsub(/\(call obj_load dir key n\)/,
                     "(let observed (call io_write (u32 2) (fill u8 8192 46) (u32 1)) &)",body)!=1) exit 1
            print "(set hist_read_event " body
            found++
        }
        END { if (found!=1) exit 1; print ")" }
    ' "$source"
} > "$tmp/change"
"$author" change "$source" < "$tmp/change" > "$tmp/probe.apace"
"$tools/apace-process" --canonical "$tmp/probe.apace" "$probe"

project=$("$ac" id)
author_id=$("$ac" id)
db=$tmp/loose
tree=$tmp/tree
snap=$("$ac" snapshot "$db" "$tree" --source module)
empty=$("$ac" snapshot "$db" "$tree")
record() {
    "$1" "$2" "$db" "$project" "$3" --parent "$4" --event "$5" --author "$author_id"
}
check() {
    expected=$(printf '{"head":"%s","events":%d,"revisions":%d,"reused":%d,"replayed":%d}' \
        "$head" "$events" "$revisions" "$1" "$((events-$1))")
    actual=$("$probe" verify-history "$db" "$project" ${3:+"$3"} 2> "$tmp/count")
    test "$actual" = "$expected" && test "$(cat "$tmp/count")" = "$2" || {
        echo "Expected $expected with '$2' event reads. Got $actual with '$(cat "$tmp/count")'." >&2
        exit 1
    }
}
first=$("$ac" id)
same=$("$ac" id)
record "$ac" checkpoint "$snap" none "$first" > /dev/null
initial=$("$ac" head "$db" "$project")
record "$ac" checkpoint "$snap" "$initial" "$same" > /dev/null
record "$ac" checkpoint "$empty" "$initial" "$("$ac" id)" > /dev/null
head=$("$ac" head "$db" "$project")
record "$ac" checkpoint "$empty" "$head" "$("$ac" id)" > /dev/null
events=4
revisions=2
# The same reader also works before the first compaction. Count actual
# expansions and check that a missing historical object still blocks it.
check 0 ....
check 4 ''
mv "$db/objects/$initial" "$tmp/removed"
if "$probe" head "$db" "$project" > "$tmp/out" 2> "$tmp/error"; then exit 1; fi
test ! -s "$tmp/out" && test -s "$tmp/error" || exit 1
mv "$tmp/removed" "$db/objects/$initial"
check 4 ''
"$ac" compact "$db" "$tmp/packed"
# Grow beyond the first refresh interval without changing the head. Once
# the index catches up, no old receipt should need to be expanded again.
while [ "$events" -lt 68 ]; do
    events=$((events+1))
    record "$ac" checkpoint "$empty" "$head" "$(printf '@%032d' "$events")" > /dev/null
done
check 4 "$(printf '%068d' 0 | tr 0 .)"
check 68 ''
events=4
mv "$cache" "$tmp/loose-cache"
mkdir "$cache"
db=$tmp/packed
catalog=$db/objects/.checkpoints-$project/catalog

# The report goes through a pipe. A small file size limit must disable the
# optional index write without losing the verified answer or the marker.
(set +x; ulimit -f 1; check 0 .... --full)
check 4 ....
check 4 ''
check 0 .... --full
check 4 ''
"$probe" projects "$db" > "$tmp/projects" 2> "$tmp/count"
test "$(cat "$tmp/count")" = ....
"$probe" verify-store "$db" > "$tmp/verified" 2> "$tmp/count"
test "$(cat "$tmp/count")" = ....
set -- "$cache/p${project#@}"-*/*
test "$#" = 1 && test -s "$1" || exit 1
index=$1
cp "$index" "$tmp/good"
# A repeated full check must read all four events. Leave the index in place
# until an ordinary read has reason to replace it.
original=$(ls -i "$index")
check 0 .... --full
test "$(ls -i "$index")" = "$original"
# A changed byte, truncation and an interrupted publication must all cause
# ordinary replay. The next successful read repairs the private index.
printf '\377' | dd of="$index" bs=1 seek=24 conv=notrunc 2>/dev/null
check 0 .... --full
check 4 ....
cmp "$tmp/good" "$index"
check 4 ''
# A bad final row must invalidate all previously decoded tables. A bogus
# count in the header must fail the size check before allocation.
end=$(wc -c < "$index")
printf '\377' | dd of="$index" bs=1 seek="$((end - 1))" conv=notrunc 2>/dev/null
check 4 ....
cmp "$tmp/good" "$index"
check 4 ''
printf '\377\377\377\377' | dd of="$index" bs=1 seek=28 conv=notrunc 2>/dev/null
check 4 ....
cmp "$tmp/good" "$index"
check 4 ''
: > "$index"
check 4 ....
check 4 ''
mv "$index" "${index%/*}/next"
check 4 ....
check 4 ''
mv "$index" "$tmp/away"
ln -s "$tmp/away" "$index"
check 4 ....
test -L "$index"
cmp "$tmp/good" "$tmp/away"
rm "$index"
mv "$tmp/away" "$index"
check 4 ''

# Losing the marker still forces replay. A different catalog with the same
# head must not be mistaken for the original ordered prefix.
rm "$cache/$project"-*/*
check 0 ....
check 4 ''
cp "$catalog" "$tmp/original"
{ sed -n '2,3p' "$catalog"; sed -n '5,6p' "$catalog"; } > "$tmp/rows"
{ "$ac" key "$tmp/rows"; cat "$tmp/rows"; } > "$tmp/short"
mv "$tmp/short" "$catalog"
events=3
check 0 ...
check 3 ''
mv "$tmp/original" "$catalog"
events=4
check 0 ....
check 4 ''

# Resolve receipts and retired IDs from the packed prefix. A failed edit
# cannot resurrect a definition. A restore to its earlier revision can.
if record "$probe" checkpoint "$snap" "$head" "$("$ac" id)" > "$tmp/out" 2> "$tmp/error"; then exit 1; fi
test ! -s "$tmp/out"
grep -q '^retired' "$tmp/error"
record "$probe" checkpoint "$snap" "$initial" "$same" > "$tmp/retried" 2> "$tmp/count"
test ! -s "$tmp/count"
"$ac" receipt "$db" "$project" "$same" > "$tmp/expected"
cmp "$tmp/expected" "$tmp/retried"
restore=$("$ac" id)
record "$ac" restore "$initial" "$head" "$restore" > "$tmp/saved"
head=$("$ac" head "$db" "$project")
events=5
revisions=3
check 4 .
check 5 .
record "$probe" checkpoint "$snap" "$head" "$("$ac" id)" > "$tmp/extra" 2> "$tmp/count"
test "$(cat "$tmp/count")" = .
events=6
check 6 ..
check 0 ...... --full
check 6 ''
for command in receipts log; do
    "$ac" "$command" "$db" "$project" > "$tmp/expected"
    "$probe" "$command" "$db" "$project" > "$tmp/out" 2> "$tmp/count"
    test ! -s "$tmp/count"
    cmp "$tmp/expected" "$tmp/out"
done

# Rebuild after more loose data has arrived. Check old receipts and restore
# targets on both sides of the boundary. Even a note or an asset outside the
# pack must still be verified before resuming.
dd if=/dev/zero of="$tree/asset" bs=65536 count=16 2>/dev/null
printf x >> "$tree/asset"
printf 'loose\000note' > "$tmp/note"
large=$("$ac" snapshot "$db" "$tree" --file asset --source module)
latest=$("$ac" id)
"$ac" checkpoint "$db" "$project" "$large" --note "$tmp/note" --event "$latest" \
    --parent "$head" --author "$author_id" > "$tmp/large"
head=$("$ac" head "$db" "$project")
events=7
revisions=4
check 6 .
rm "$cache/p${project#@}"-*/*
check 7 .......
check 7 ''
for id in "$first" "$restore" "$latest"; do
    "$ac" receipt "$db" "$project" "$id" > "$tmp/expected"
    "$probe" receipt "$db" "$project" "$id" > "$tmp/out" 2> "$tmp/count"
    test ! -s "$tmp/count"
    cmp "$tmp/expected" "$tmp/out"
done
for key in "$(sed -n '7p' "$catalog")" "$("$ac" key "$tree/asset")" "$("$ac" key "$tmp/note")" "$large"; do
    mv "$db/objects/$key" "$tmp/absent"
    if "$probe" verify-history "$db" "$project" > "$tmp/out" 2> "$tmp/error"; then exit 1; fi
    test ! -s "$tmp/out" && test -s "$tmp/error" || exit 1
    mv "$tmp/absent" "$db/objects/$key"
    check 7 ''
done
record "$probe" restore "$(sed -n '7p' "$catalog")" "$head" "$("$ac" id)" > "$tmp/back" 2> "$tmp/count"
test ! -s "$tmp/count"
head=$("$ac" head "$db" "$project")
events=8
revisions=5
check 8 .
check 0 ........ --full
echo 'Loose and packed prefixes, tail replay, private index recovery, identity and retry checks passed.'
