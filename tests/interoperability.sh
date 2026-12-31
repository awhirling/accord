#!/bin/sh
# Compare two prebuilt Accord CLIs. All project data lives in fresh stores.
set -eu
umask 077
export LC_ALL=C
if [ "$#" -ne 2 ] || [ ! -f "$1" ] || [ ! -x "$1" ] || [ ! -f "$2" ] || [ ! -x "$2" ]; then
    echo "Usage: $0 FIRST_ACCORD SECOND_ACCORD" >&2
    exit 2
fi
left_cli=$1
right_cli=$2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-interop.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/shared store"
mirror=$tmp/mirror
tree=$tmp/tree
mkdir "$db" "$mirror" "$tree"
project=$("$left_cli" id)
author=$("$right_cli" id)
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
first=$("$left_cli" snapshot "$db" "$tree" --source code --file asset)
second=$("$right_cli" snapshot "$db" "$tree" --file plain)
test "$first" = "$("$right_cli" snapshot "$mirror" "$tree" --source code --file asset)"
test "$second" = "$("$left_cli" snapshot "$mirror" "$tree" --file plain)"
start=$("$left_cli" id)
noop=$("$right_cli" id)
publish "$left_cli" "$right_cli" checkpoint "$first" none "$start" "$tmp/note"
base=$("$right_cli" head "$db" "$project")
publish "$right_cli" "$left_cli" checkpoint "$first" "$base" "$noop" "$tmp/same"
test "$base" = "$("$left_cli" head "$db" "$project")"
publish "$left_cli" "$right_cli" checkpoint "$second" "$base" "$("$left_cli" id)" "$tmp/empty"
edit=$("$right_cli" head "$db" "$project")
for cli in "$left_cli" "$right_cli"; do
    reject "$cli" checkpoint "$db" "$project" "$first" --parent "$edit" --author "$author" --event "$("$cli" id)"
    grep -q 'retired' "$tmp/err"
done
publish "$right_cli" "$left_cli" restore "$base" "$edit" "$("$right_cli" id)" "$tmp/empty"
tip=$("$left_cli" head "$db" "$project")
test "$tip" != "$base"
test "$tip" != "$edit"
printf '{"event":"%s","status":"unchanged","revision":"%s","snapshot":"%s","head":"%s"}\n' \
    "$noop" "$base" "$first" "$tip" > "$tmp/expected"
for cli in "$left_cli" "$right_cli"; do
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
"$left_cli" log "$db" "$project" > "$tmp/log"
"$right_cli" log "$db" "$project" > "$tmp/replay"
cmp "$tmp/log" "$tmp/replay"
cmp "$db/$catalog" "$mirror/$catalog"
echo 'Independent catalogs, cross-installation writes, receipts, retired IDs and restore passed.'

# A different valid unchanged receipt preserves the head but invalidates
# both installations' prior decisions. A cache-free build also replays.
original=$(sed -n '4p' "$db/$catalog")
replacement=$("$left_cli" id)
"$left_cli" get "$db" "$original" > "$tmp/record"
sed "s/$noop/$replacement/" "$tmp/record" > "$tmp/replaced"
updated=$("$right_cli" put "$db" "$tmp/replaced")
sed "1d;4s/$original/$updated/" "$db/$catalog" > "$tmp/payload"
"$left_cli" key "$tmp/payload" > "$tmp/catalog"
cat "$tmp/payload" >> "$tmp/catalog"
chmod 400 "$tmp/catalog"
mv -f "$tmp/catalog" "$db/$catalog"
for cli in "$left_cli" "$right_cli"; do
    "$cli" verify-history "$db" "$project" > "$tmp/fresh"
    report "$tip" 4 3 0 | cmp - "$tmp/fresh"
    reject "$cli" receipt "$db" "$project" "$noop"
    "$cli" receipt "$db" "$project" "$replacement" > "$tmp/receipt"
    sed "s/$noop/$replacement/" "$tmp/expected" | cmp - "$tmp/receipt"
done
# A changed dependency, even in an old unchanged event, must block a
# cached history read and any new publication without changing the catalog.
note=$("$left_cli" key "$tmp/same")
cp "$db/$catalog" "$tmp/good"
mv "$db/objects/$note" "$tmp/object"
printf 'unchanged\001' > "$db/objects/$note"
chmod 400 "$db/objects/$note"
for cli in "$left_cli" "$right_cli"; do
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
alternate=$("$left_cli" snapshot "$db" "$tree")
left=$("$left_cli" id)
right=$("$right_cli" id)
race "$left_cli" "$second" "$left" > "$tmp/a" 2> "$tmp/ea" &
one=$!
race "$right_cli" "$alternate" "$right" > "$tmp/b" 2> "$tmp/eb" &
two=$!
wins=0
if wait "$one"; then wins=$((wins+1)); chosen=$second; event=$left; reply=a; lost=b; fi
if wait "$two"; then wins=$((wins+1)); chosen=$alternate; event=$right; reply=b; lost=a; fi
test "$wins" -eq 1
test ! -s "$tmp/$lost"
grep -q 'stale parent' "$tmp/e$lost"
tip=$("$left_cli" head "$db" "$project")
for cli in "$left_cli" "$right_cli"; do
    test "$("$cli" resolve "$db" "$project" "$tip")" = "$chosen"
    "$cli" receipt "$db" "$project" "$event" > "$tmp/winner"
    cmp "$tmp/$reply" "$tmp/winner"
done
left=$("$left_cli" id)
right=$("$right_cli" id)
race "$left_cli" "$chosen" "$left" > "$tmp/a" &
one=$!
race "$right_cli" "$chosen" "$right" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
"$right_cli" receipt "$db" "$project" "$left" > "$tmp/other"
cmp "$tmp/a" "$tmp/other"
"$left_cli" receipt "$db" "$project" "$right" > "$tmp/other"
cmp "$tmp/b" "$tmp/other"
# Simultaneous submissions of the same restore must commit exactly once.
event=$("$right_cli" id)
restore() {
    "$1" restore "$db" "$project" "$base" --parent "$tip" --event "$event" \
        --author "$author" --note - < "$tmp/note"
}
restore "$left_cli" > "$tmp/a" &
one=$!
restore "$right_cli" > "$tmp/b" &
two=$!
wait "$one"
wait "$two"
cmp "$tmp/a" "$tmp/b"
tip=$("$right_cli" head "$db" "$project")
for cli in "$left_cli" "$right_cli"; do
    test "$("$cli" resolve "$db" "$project" "$tip")" = "$first"
    "$cli" receipt "$db" "$project" "$event" > "$tmp/reply"
    cmp "$tmp/a" "$tmp/reply"
    "$cli" verify-history "$db" "$project" --full > "$tmp/full"
    report "$tip" 8 5 0 | cmp - "$tmp/full"
done
echo 'Competing writers, unchanged events and simultaneous restores passed.'
