#!/bin/sh
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-checkpoints.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/local store"
root="$tmp/source"
mkdir "$db" "$root"
id() { ./accord id; }
project=$(id)
other=$(id)
author=$(id)
test "$project" != "$other"
printf '%s\n' "$author" | grep -Eq '^@[a-f0-9]{32}$'
reject() {
    if ./accord "$@" > "$tmp/rejected" 2> "$tmp/error"; then
        echo "Unexpected history success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/rejected" && test -s "$tmp/error" || exit 1
}
head_key() { ./accord head "$db" "$project"; }
page() { ./accord log "$db" "$project" "$@"; }
receipts() { ./accord receipts "$db" "$project" "$@"; }
record() {
    ./accord "$1" "$db" "$project" "$2" --author "$author" --parent "$3" --event "$4"
}
reject_record() {
    reject "$1" "$db" "$project" "$2" --author "$author" --parent "$3" --event "$4"
}
test "$(head_key)" = none
test "$(./accord log "$db" "$project")" = '[]'
test "$(page --limit 1)" = '[]'
test "$(receipts)" = '[]'
test ! -e "$db/objects"
empty=$(./accord snapshot "$db" "$root")
printf '\000\377intent\r\n' > "$tmp/note"
note=$(./accord key "$tmp/note")
printf 'one\n' > "$root/a"
s1=$(./accord snapshot "$db" "$root" --file a)
printf 'two\n' > "$root/a"
chmod 700 "$root/a"
s2=$(./accord snapshot "$db" "$root" --file a)
test "$(head_key)" = none
test "$(./accord log "$db" "$project")" = '[]'
reject head "$db" '../project'
reject checkpoint "$db" "$project" "$s1" --author "$author" --parent none --event @BAD
reject checkpoint "$db" "$project" "$s1" --author "$author" --parent none --parent none
reject_record checkpoint "$note" none "$(id)"
reject_record restore "$s1" none "$(id)"
reject accept "$db" "$project" "$s1"
test "$(head_key)" = none

start=$(id)
./accord checkpoint "$db" "$project" "$s1" --author "$author" --event "$start" \
    --parent none --note "$tmp/note" > "$tmp/receipt"
r1=$(head_key)
test "$(./accord log "$db" "$project")" = \
    "[{\"revision\":\"$r1\",\"parent\":\"none\",\"snapshot\":\"$s1\",\"action\":\"start\",\"event\":\"$start\",\"author\":\"$author\",\"note\":\"$note\"}]"
./accord get "$db" "$note" > "$tmp/read-note"
cmp "$tmp/note" "$tmp/read-note"
./accord receipt "$db" "$project" "$start" > "$tmp/lookup"
cmp "$tmp/receipt" "$tmp/lookup"
reject_record restore "$r1" "$r1" "$(id)"
reject_record checkpoint "$s1" none "$(id)"
grep -q 'stale parent' "$tmp/error"
# A retry must match every original field, including an empty or binary note.
reject_record checkpoint "$s1" none "$start"
grep -q 'different request' "$tmp/error"
reject checkpoint "$db" "$project" "$s1" --event "$start" --parent none --author "$other" --note "$tmp/note"
reject checkpoint "$db" "$project" "$s1" --event "$start" --parent "$r1" --author "$author" --note "$tmp/note"
reject checkpoint "$db" "$project" "$s2" --event "$start" --parent none --author "$author" --note "$tmp/note"
reject restore "$db" "$project" "$s1" --event "$start" --parent none --author "$author" --note "$tmp/note"

# Independent projects can share snapshots and event spellings, but a
# revision from the other chain is never an eligible restore target.
./accord checkpoint "$db" "$other" "$s1" --event "$start" --author "$author" --parent none > /dev/null
foreign=$(./accord head "$db" "$other")
test "$foreign" != "$r1"
reject_record restore "$foreign" "$r1" "$(id)"
reject resolve "$db" "$project" "$foreign"
reject resolve "$db" "$project" "$foreign" --with-head
reject resolve "$db" "$(id)" "$r1" --with-head
reject resolve "$db" "$project" "$r1" --with-head --with-head
reject resolve "$db" "$project" "$r1" --full
reject resolve "$db" "$project" --with-head "$r1"
reject resolve "$db" "$project" "$s1" --with-head
reject receipt "$db" "$project" "$start" --with-head
reject log "$db" "$project" --before "$foreign"
grep -q 'unknown checkpoint revision' "$tmp/error"
reject log "$db" "$project" --limit 1 --before "$s1"
reject log "$db" "$(id)" --before "$r1"
for limit in '' 0 01 -1 +1 '1 ' ' 1' 1.1 1x 4294967296 9999999999 42949672950; do
    reject log "$db" "$project" --limit "$limit"
done
reject log "$db" "$project" --before
reject log "$db" "$project" --before "$start"
reject log "$db" "$project" --limit
grep -Fq 'log STORE PROJECT [--limit N] [--before REVISION]' "$tmp/error"
reject log "$db" "$project" --limit 1 --limit 2
reject log "$db" "$project" --before "$r1" --before "$r1"
reject log "$db" "$project" --limit 1 --before "$r1" --limit 2
reject log "$db" "$project" --after "$r1"

noop=$(id)
record checkpoint "$s1" "$r1" "$noop" > "$tmp/noop"
grep -Fq '"status":"unchanged"' "$tmp/noop"
test "$(head_key)" = "$r1"
edit=$(id)
record checkpoint "$s2" "$r1" "$edit" > /dev/null
r2=$(head_key)
test "$(record checkpoint "$s1" "$r1" "$noop")" = \
    "{\"event\":\"$noop\",\"status\":\"unchanged\",\"revision\":\"$r1\",\"snapshot\":\"$s1\",\"head\":\"$r2\"}"
reject_record checkpoint "$s2" "$r1" "$noop"
test "$(head_key)" = "$r2"
# A new head between pages must not change what comes before r2.
page --limit 1 > "$tmp/second"
page --before "$r2" --limit 1 > "$tmp/first"
back=$(id)
record restore "$r1" "$r2" "$back" > /dev/null
r3=$(head_key)
test "$r3" != "$r1"
again=$(id)
record restore "$r1" "$r3" "$again" > "$tmp/same"
grep -Fq '"status":"unchanged"' "$tmp/same"
test "$(head_key)" = "$r3"
# The last save was unchanged. The current revision came from a restore.
resolve_pair() { ./accord resolve "$db" "$project" "$1" --with-head; }
printf '%s\n' "$s2" "$r3" "$s1" > "$tmp/expected"
resolve_pair "$r2" > "$tmp/pair"
cmp "$tmp/expected" "$tmp/pair"
printf '%s\n' "$s1" "$r3" "$s1" > "$tmp/expected"
resolve_pair "$r3" > "$tmp/pair"
cmp "$tmp/expected" "$tmp/pair"
if resolve_pair "$r1" >&- 2> "$tmp/error"; then exit 1; fi
./accord log "$db" "$project" > "$tmp/log"
test "$(wc -l < "$tmp/log")" -eq 3
grep -Fq "\"target\":\"$r1\"" "$tmp/log"
# A single verified page includes unchanged saves, each with the current head.
receipt() { ./accord receipt "$db" "$project" "$1"; }
printf '[%s,\n%s,\n%s,\n%s,\n%s]\n' "$(receipt "$again")" "$(receipt "$back")" \
    "$(receipt "$edit")" "$(receipt "$noop")" "$(receipt "$start")" > "$tmp/expected"
receipts > "$tmp/receipts"
cmp "$tmp/receipts" "$tmp/expected"
test "$(receipts --limit 1)" = "[$(receipt "$again")]"
test "$(receipts --before "$edit" --limit 1)" = "[$(receipt "$noop")]"
test "$(receipts --limit 1 --before "$noop")" = "[$(receipt "$start")]"
test "$(receipts --before "$start")" = '[]'
reject receipts "$db" "$project" --before "$r2"
reject receipts "$db" "$project" --before "$(id)"
reject receipts "$db" "$other" --before "$again"
reject receipts "$db" "$project" --limit 0
reject receipts "$db" "$project" --limit 2 --limit 3
reject receipts "$db" "$project" --before "$start" --before "$edit"
if receipts >&- 2> "$tmp/error"; then exit 1; fi
# Pages count revisions, skipping unchanged checkpoints and restores.
page --limit 1 > "$tmp/newest"
page --before "$r3" --limit 1 > "$tmp/saved"
cmp "$tmp/second" "$tmp/saved"
page --limit 1 --before "$r2" > "$tmp/oldest"
cmp "$tmp/first" "$tmp/oldest"
test "$(page --before "$r1")" = '[]'
test "$(page --before "$r1" --limit 1)" = '[]'
page --limit 4294967295 > "$tmp/all"
cmp "$tmp/log" "$tmp/all"
sed -n '1s/,$/]/p' "$tmp/log" > "$tmp/expected"
cmp "$tmp/expected" "$tmp/newest"
sed -n '2s/^/[/;2s/,$/]/p' "$tmp/log" > "$tmp/expected"
cmp "$tmp/expected" "$tmp/second"
sed -n '3s/^/[/p' "$tmp/log" > "$tmp/expected"
cmp "$tmp/expected" "$tmp/first"
sed '1d;2s/^/[/' "$tmp/log" > "$tmp/expected"
page --before "$r3" > "$tmp/prior"
cmp "$tmp/expected" "$tmp/prior"
page --limit 2 --before "$r3" > "$tmp/prior"
cmp "$tmp/expected" "$tmp/prior"
printf 'Revision pages, intervening saves and invalid cursors passed.\n'
# Discard the original tree and keep only the offline store.
rm "$root/a"
cp -R "$db" "$tmp/offline"
./accord checkout "$tmp/offline" "$(./accord resolve "$tmp/offline" "$project" "$r2")" "$tmp/recovered"
test -x "$tmp/recovered/a"
test "$(cat "$tmp/recovered/a")" = two
./accord log "$tmp/offline" "$project" > "$tmp/log2"
cmp "$tmp/log" "$tmp/log2"

# The reservation of a retired ID survives deletion and unrelated edits.
# Restoring the original ancestor is the only way to recover that binding.
project=$(id)
sed -n '1p;3p' tests/flip.apace > "$root/code"
type=$(./accord snapshot "$db" "$root" --source code)
sed 's/label cell/label changed/' "$root/code" > "$tmp/edited"
mv "$tmp/edited" "$root/code"
edited=$(./accord snapshot "$db" "$root" --source code)
sed -n '1p;2p' tests/flip.apace | sed 's/@67eedefd02e483f9819a7e5c7b0df020/u8/g;s/@501851028d2e3ee2d23b7e5d3caa310f/@67eedefd02e483f9819a7e5c7b0df020/' > "$root/code"
fn=$(./accord snapshot "$db" "$root" --source code)
record checkpoint "$type" none "$(id)" > /dev/null
first=$(head_key)
reject_record checkpoint "$fn" "$first" "$(id)"
grep -q 'kind changed' "$tmp/error"
record checkpoint "$type" "$first" "$(id)" > /dev/null
record checkpoint "$edited" "$first" "$(id)" > /dev/null
record checkpoint "$empty" "$(head_key)" "$(id)" > /dev/null
record checkpoint "$s2" "$(head_key)" "$(id)" > /dev/null
last=$(head_key)
reject_record checkpoint "$edited" "$last" "$(id)"
grep -q 'retired' "$tmp/error"
record restore "$first" "$last" "$(id)" > /dev/null
test "$(./accord resolve "$db" "$project" "$(head_key)")" = "$type"
# The snapshot appeared before the deletion. During replay its verified
# membership can be reused, but the retired-ID rule still depends on the
# current revision. A plain edit in place of the restore must fail.
catalog=$db/objects/.checkpoints-$project/catalog
saved=$(head_key)
cp "$catalog" "$tmp/good"
./accord get "$db" "$saved" > "$tmp/saved"
bad=$(sed "s/(restore $first)/(edit)/" "$tmp/saved" | ./accord put "$db")
test "$bad" != "$saved"
tail -n +2 "$catalog" | sed "s/$saved/$bad/" > "$tmp/rows"
{ ./accord key "$tmp/rows"; cat "$tmp/rows"; } > "$tmp/bad"
chmod 400 "$tmp/bad"
mv -f "$tmp/bad" "$catalog"
reject verify-history "$db" "$project" --full
grep -q retired "$tmp/error"
reject head "$db" "$project"
reject log "$db" "$project" --before "$first" --limit 1
grep -q retired "$tmp/error"
mv -f "$tmp/good" "$catalog"
test "$(head_key)" = "$saved"
printf 'Checkpoint links, receipts, restore, offline history and retired IDs passed.\n'

# Two different changes against one parent cannot both advance the head.
project=$(id)
record checkpoint "$empty" none "$(id)" > /dev/null
base=$(head_key)
e1=$(id)
e2=$(id)
record checkpoint "$s1" "$base" "$e1" > "$tmp/a" 2> "$tmp/err-a" &
one=$!
record checkpoint "$s2" "$base" "$e2" > "$tmp/b" 2> "$tmp/err-b" &
two=$!
wins=0
if wait "$one"; then wins=$((wins+1)); fi
if wait "$two"; then wins=$((wins+1)); fi
test "$wins" -eq 1
grep -q 'stale parent' "$tmp/err-a" "$tmp/err-b"
test "$(./accord log "$db" "$project" | wc -l)" -eq 2
base=$(head_key)
# Identical concurrent publications converge on the same receipt.
event=$(id)
record checkpoint "$empty" "$base" "$event" > "$tmp/a" &
one=$!
record checkpoint "$empty" "$base" "$event" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
cmp "$tmp/a" "$tmp/b"
test "$(./accord log "$db" "$project" | wc -l)" -eq 3
# Concurrent unchanged results must retain both event bindings.
base=$(head_key)
e1=$(id)
e2=$(id)
record checkpoint "$empty" "$base" "$e1" > "$tmp/a" &
one=$!
record checkpoint "$empty" "$base" "$e2" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
./accord receipt "$db" "$project" "$e1" > "$tmp/one"
./accord receipt "$db" "$project" "$e2" > "$tmp/two"
cmp "$tmp/a" "$tmp/one"
cmp "$tmp/b" "$tmp/two"
test "$(head_key)" = "$base"
printf 'Competing writers, identical retries and concurrent unchanged receipts passed.\n'
