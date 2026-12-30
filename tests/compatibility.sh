#!/bin/sh
# Compare two prebuilt Accord CLIs. All project data lives in fresh stores.
set -eu
umask 077
export LC_ALL=C
if [ "$#" -ne 2 ] || [ ! -f "$1" ] || [ ! -x "$1" ] || [ ! -f "$2" ] || [ ! -x "$2" ]; then
    echo "Usage: $0 OLD_ACCORD_PATH NEW_ACCORD_PATH" >&2
    exit 2
fi
old=$1
new=$2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-compat.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/shared store"
mirror=$tmp/mirror
tree=$tmp/tree
mkdir "$db" "$mirror" "$tree"
project=$("$old" id)
author=$("$new" id)
catalog=objects/.checkpoints-$project/catalog

reject() {
    if "$@" > "$tmp/out" 2> "$tmp/err"; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/out"
    test -s "$tmp/err"
}
report() {
    printf '{"head":"%s","events":%d,"revisions":%d,"reused":%d,"replayed":%d}\n' \
        "$1" "$2" "$3" "$4" "$(($2 - $4))"
}
# Every publication has an independent counterpart in the other store.
# Retry it across builds using stdin, then check the exact catalog bytes.
publish() {
    "$1" "$3" "$db" "$project" "$4" --parent "$5" --event "$6" --author "$author" \
        --note "$7" > "$tmp/original"
    "$2" "$3" "$mirror" "$project" "$4" --parent "$5" --event "$6" --author "$author" \
        --note "$7" > "$tmp/peer"
    cmp "$tmp/original" "$tmp/peer"
    "$2" "$3" "$db" "$project" "$4" --parent "$5" --event "$6" --author "$author" \
        --note - < "$7" > "$tmp/retry"
    "$2" receipt "$db" "$project" "$6" > "$tmp/receipt"
    cmp "$tmp/original" "$tmp/retry"
    cmp "$tmp/original" "$tmp/receipt"
    cmp "$db/$catalog" "$mirror/$catalog"
}

# A source definition and executable binary disappear in the second revision.
printf '%s\n' '(apace 0)' '(type @123456789abcdef0123456789abcdef0 (label sample) (shape (record (byte u8))))' > "$tree/code"
printf 'asset\000\377\n' > "$tree/asset"
chmod 700 "$tree/asset"
printf 'next\n' > "$tree/plain"
dd if=/dev/zero of="$tmp/note" count=1 bs=8192 2>/dev/null
printf '\377intent\r\n' >> "$tmp/note"
: > "$tmp/empty"
printf 'unchanged\000' > "$tmp/same"
first=$("$old" snapshot "$db" "$tree" --source code --file asset)
second=$("$new" snapshot "$db" "$tree" --file plain)
test "$first" = "$("$new" snapshot "$mirror" "$tree" --source code --file asset)"
test "$second" = "$("$old" snapshot "$mirror" "$tree" --file plain)"
start=$("$old" id)
noop=$("$new" id)
publish "$old" "$new" checkpoint "$first" none "$start" "$tmp/note"
base=$("$new" head "$db" "$project")
publish "$new" "$old" checkpoint "$first" "$base" "$noop" "$tmp/same"
test "$base" = "$("$old" head "$db" "$project")"
publish "$old" "$new" checkpoint "$second" "$base" "$("$old" id)" "$tmp/empty"
edit=$("$new" head "$db" "$project")
for cli in "$old" "$new"; do
    reject "$cli" checkpoint "$db" "$project" "$first" --parent "$edit" --author "$author" --event "$("$cli" id)"
    grep -q 'retired' "$tmp/err"
done
publish "$new" "$old" restore "$base" "$edit" "$("$new" id)" "$tmp/empty"
tip=$("$old" head "$db" "$project")
test "$tip" != "$base"
test "$tip" != "$edit"
printf '{"event":"%s","status":"unchanged","revision":"%s","snapshot":"%s","head":"%s"}\n' \
    "$noop" "$base" "$first" "$tip" > "$tmp/expected"
for cli in "$old" "$new"; do
    test "$("$cli" head "$db" "$project")" = "$tip"
    test "$("$cli" resolve "$db" "$project" "$tip")" = "$first"
    "$cli" checkpoint "$db" "$project" "$first" --parent "$base" --event "$noop" \
        --author "$author" --note "$tmp/same" > "$tmp/retry"
    cmp "$tmp/expected" "$tmp/retry"
    reject "$cli" checkpoint "$db" "$project" "$first" --parent "$base" --event "$noop" --author "$author"
    grep -q 'different request' "$tmp/err"
    "$cli" verify-history "$db" "$project" --full > "$tmp/full"
    report "$tip" 4 3 0 | cmp - "$tmp/full"
    warm=$("$cli" verify-history "$db" "$project")
    if [ "$warm" != "$(report "$tip" 4 3 4)" ]; then
        test "$warm" = "$(report "$tip" 4 3 0)"
        echo "No verification cache in use for $cli. Checking full replay."
    fi
done
"$old" log "$db" "$project" > "$tmp/log"
"$new" log "$db" "$project" > "$tmp/replay"
cmp "$tmp/log" "$tmp/replay"
cmp "$db/$catalog" "$mirror/$catalog"
echo 'Independent catalogs, cross-build writes, receipts, retired IDs and restore passed.'

# A different valid unchanged receipt preserves the head but invalidates
# both installations' prior decisions. A cache-free build also replays.
original=$(sed -n '4p' "$db/$catalog")
replacement=$("$old" id)
"$old" get "$db" "$original" > "$tmp/record"
sed "s/$noop/$replacement/" "$tmp/record" > "$tmp/replaced"
updated=$("$new" put "$db" "$tmp/replaced")
sed "1d;4s/$original/$updated/" "$db/$catalog" > "$tmp/payload"
"$old" key "$tmp/payload" > "$tmp/catalog"
cat "$tmp/payload" >> "$tmp/catalog"
chmod 400 "$tmp/catalog"
mv -f "$tmp/catalog" "$db/$catalog"
for cli in "$old" "$new"; do
    "$cli" verify-history "$db" "$project" > "$tmp/fresh"
    report "$tip" 4 3 0 | cmp - "$tmp/fresh"
    reject "$cli" receipt "$db" "$project" "$noop"
    "$cli" receipt "$db" "$project" "$replacement" > "$tmp/receipt"
    sed "s/$noop/$replacement/" "$tmp/expected" | cmp - "$tmp/receipt"
done
# A changed dependency, even in an old unchanged event, must block a
# cached history read and any new publication without changing the catalog.
note=$("$old" key "$tmp/same")
cp "$db/$catalog" "$tmp/good"
mv "$db/objects/$note" "$tmp/object"
printf 'unchanged\001' > "$db/objects/$note"
chmod 400 "$db/objects/$note"
for cli in "$old" "$new"; do
    reject "$cli" log "$db" "$project"
    grep -Fq "$note" "$tmp/err"
    reject "$cli" checkpoint "$db" "$project" "$second" --parent "$tip" --author "$author" --event "$("$cli" id)"
    cmp "$db/$catalog" "$tmp/good"
done
mv -f "$tmp/object" "$db/objects/$note"
echo 'Same-head catalog replacement and damaged note rejection passed.'

# Launch both writers before waiting. Different children of one parent
# have one winner. Concurrent unchanged events must both remain visible.
race() {
    "$1" checkpoint "$db" "$project" "$2" --parent "$tip" --event "$3" --author "$author"
}
alternate=$("$old" snapshot "$db" "$tree")
left=$("$old" id)
right=$("$new" id)
race "$old" "$second" "$left" > "$tmp/a" 2> "$tmp/ea" &
one=$!
race "$new" "$alternate" "$right" > "$tmp/b" 2> "$tmp/eb" &
two=$!
wins=0
if wait "$one"; then wins=$((wins+1)); chosen=$second; event=$left; reply=a; lost=b; fi
if wait "$two"; then wins=$((wins+1)); chosen=$alternate; event=$right; reply=b; lost=a; fi
test "$wins" -eq 1
test ! -s "$tmp/$lost"
grep -q 'stale parent' "$tmp/e$lost"
tip=$("$old" head "$db" "$project")
for cli in "$old" "$new"; do
    test "$("$cli" resolve "$db" "$project" "$tip")" = "$chosen"
    "$cli" receipt "$db" "$project" "$event" > "$tmp/winner"
    cmp "$tmp/$reply" "$tmp/winner"
done
left=$("$old" id)
right=$("$new" id)
race "$old" "$chosen" "$left" > "$tmp/a" &
one=$!
race "$new" "$chosen" "$right" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
"$new" receipt "$db" "$project" "$left" > "$tmp/other"
cmp "$tmp/a" "$tmp/other"
"$old" receipt "$db" "$project" "$right" > "$tmp/other"
cmp "$tmp/b" "$tmp/other"
# Simultaneous submissions of the same restore must commit exactly once.
event=$("$new" id)
restore() {
    "$1" restore "$db" "$project" "$base" --parent "$tip" --event "$event" \
        --author "$author" --note - < "$tmp/note"
}
restore "$old" > "$tmp/a" &
one=$!
restore "$new" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
cmp "$tmp/a" "$tmp/b"
tip=$("$new" head "$db" "$project")
for cli in "$old" "$new"; do
    test "$("$cli" resolve "$db" "$project" "$tip")" = "$first"
    "$cli" receipt "$db" "$project" "$event" > "$tmp/reply"
    cmp "$tmp/a" "$tmp/reply"
    "$cli" verify-history "$db" "$project" --full > "$tmp/full"
    report "$tip" 8 5 0 | cmp - "$tmp/full"
done
echo 'Competing writers, unchanged events and simultaneous restores passed.'
