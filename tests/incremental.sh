#!/bin/sh
# Compare independent CLI invocations against a fresh replay. Use two
# private installations so competing readers do not share a verifier.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-prefix.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/store"
mkdir "$db"
for build in one two; do
    bin="$tmp/$build/.build"
    mkdir -p "$bin/verified"
    cp accord "$tmp/$build"
    cp .build/host .build/graph .build/compare .build/store .build/history "$bin"
done
one="$tmp/one/accord"
two="$tmp/two/accord"
index="$tmp/one/.build/verified"
p=$("$one" id)
author=$("$one" id)
empty=$("$one" snapshot "$db" .)
cp tests/flip.apace "$tmp/code"
printf 'abcdefgh' > "$tmp/asset"
source=$("$one" snapshot "$db" "$tmp" --source code --file asset)
asset=$("$one" key "$tmp/asset")
printf 'first intent\n' > "$tmp/note"
note=$("$one" key "$tmp/note")
expect() {
    report=$("$one" verify-history "$db" "$p" ${5:+"$5"})
    test "$report" = "{\"head\":\"$1\",\"events\":$2,\"revisions\":$3,\"reused\":$4,\"replayed\":$(($2-$4))}" ||
        { echo "Unexpected history verification result: $report" >&2; exit 1; }
}
reject() {
    if "$one" "$@" > "$tmp/out" 2> "$tmp/err"; then
        echo "Unexpected success: $*" >&2
        exit 1
    fi
    test ! -s "$tmp/out"
    test -s "$tmp/err"
}
expect none 0 0 0
reject verify-history "$db" "$p" --bad
e=$("$one" id)
"$one" checkpoint "$db" "$p" "$source" --parent none --author "$author" --event "$e" \
    --note "$tmp/note" > "$tmp/root"
r0=$("$one" head "$db" "$p")
expect "$r0" 1 1 1
# A different build appends both a no-op receipt and a real revision.
noop=$("$two" id)
"$two" checkpoint "$db" "$p" "$source" --parent "$r0" --author "$author" --event "$noop" > /dev/null
"$two" checkpoint "$db" "$p" "$empty" --parent "$r0" --author "$author" --event "$("$two" id)" > /dev/null
r1=$("$two" head "$db" "$p")
expect "$r1" 3 2 1
expect "$r1" 3 2 3
"$one" log "$db" "$p" > "$tmp/warm"
"$one" receipt "$db" "$p" "$noop" > "$tmp/warm-receipt"
reject checkpoint "$db" "$p" "$source" --parent "$r1" --author "$author" --event "$("$one" id)"
grep -q 'retired' "$tmp/err"
expect "$r1" 3 2 0 --full
"$one" log "$db" "$p" > "$tmp/cold"
"$one" receipt "$db" "$p" "$noop" > "$tmp/cold-receipt"
cmp "$tmp/warm" "$tmp/cold"
cmp "$tmp/warm-receipt" "$tmp/cold-receipt"
grep -Fq '"status":"unchanged"' "$tmp/warm-receipt"
expect "$r1" 3 2 3

# Exact catalog prefix, including unchanged events. Replace a no-op with
# another valid receipt at the same position without changing ANY head.
catalog="$db/objects/.checkpoints-$p/catalog"
original=$(sed -n '4p' "$catalog")
replacement=$("$one" id)
new=$("$one" get "$db" "$original" | sed "s/$noop/$replacement/" | "$one" put "$db")
sed "1d;4s/$original/$new/" "$catalog" > "$tmp/body"
{ "$one" key "$tmp/body"; cat "$tmp/body"; } > "$tmp/catalog"
mv "$tmp/catalog" "$catalog"
expect "$r1" 3 2 0
reject receipt "$db" "$p" "$noop"
"$one" receipt "$db" "$p" "$replacement" > /dev/null
expect "$r1" 3 2 3
"$one" restore "$db" "$p" "$r0" --parent "$r1" --author "$author" --event "$("$one" id)" > /dev/null
r2=$("$one" head "$db" "$p")
expect "$r2" 4 3 4
expect "$r2" 4 3 0 --full

# Keep the verified prefix but append an event that already occurred.
# A failed suffix cannot poison the index or release a partial log.
cp "$catalog" "$tmp/committed"
{ tail -n +2 "$catalog"; printf '%s\n' "$new"; } > "$tmp/body"
{ "$one" key "$tmp/body"; cat "$tmp/body"; } > "$tmp/invalid"
mv "$tmp/invalid" "$catalog"
reject log "$db" "$p"
grep -q 'duplicate checkpoint event' "$tmp/err"
reject verify-history "$db" "$p" --full
mv "$tmp/committed" "$catalog"
expect "$r2" 4 3 4

# Missing, damaged and unavailable indexes are disposable. A link cannot
# supply decisions or be followed when refreshing the index.
set -- "$index"/"$p"-*
test "$#" -eq 1 && test -f "$1"
memo=$1
rm "$memo"
(
    # Publication of a disposable index can fail independently.
    ulimit -f 1
    expect "$r2" 4 3 0
)
test ! -e "$memo"
expect "$r2" 4 3 0
expect "$r2" 4 3 4
printf 'damaged' | dd of="$memo" conv=notrunc 2>/dev/null
expect "$r2" 4 3 0
mv "$memo" "$tmp/old"
ln -s "$tmp/old" "$memo"
expect "$r2" 4 3 0
test -L "$memo"
rm "$memo"
mv "$tmp/old" "$memo"
expect "$r2" 4 3 4

# The original note, an old revision, the unchanged record, the asset and
# a nested part must all remain intact. Even same-size damage with restored
# timestamps must fail without producing a receipt or changing the catalog.
part=$(printf '(label cell)\n' | "$one" key)
cp "$catalog" "$tmp/good"
for key in "$note" "$r0" "$new" "$asset" "$part"; do
    object="$db/objects/$key"
    cp -p "$object" "$tmp/object"
    chmod 600 "$object"
    printf '\377' | dd of="$object" conv=notrunc 2>/dev/null
    touch -r "$tmp/object" "$object"
    chmod 400 "$object"
    reject verify-history "$db" "$p"
    grep -Fq "$key" "$tmp/err"
    reject checkpoint "$db" "$p" "$empty" --parent "$r2" --author "$author" --event "$("$one" id)"
    cmp "$catalog" "$tmp/good"
    mv "$tmp/object" "$object"
done
expect "$r2" 4 3 4
printf 'Incremental history, full replay, exact prefix, lost indexes and damaged dependencies passed.\n'

# Exercise the Apace batch reader directly at its row limit.
empty_key=$("$one" key </dev/null)
printf '\000\000\000\000\103%s' "$empty_key" > "$tmp/row"
cp "$tmp/row" "$tmp/rows"
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    cat "$tmp/rows" "$tmp/rows" > "$tmp/double"
    mv "$tmp/double" "$tmp/rows"
done
{ printf 'B\000'; cat "$tmp/rows"; } > "$tmp/request"
.build/store < "$tmp/request" > "$tmp/reply"
printf '\001' | cmp - "$tmp/reply"
cat "$tmp/row" >> "$tmp/request"
if .build/store < "$tmp/request" > "$tmp/reply"; then exit 1; fi
test ! -s "$tmp/reply"
for invalid in 'B\000' 'B\000\377\377\377\377\103' 'B\000\000\000\000\001\103'; do
    if printf '%b' "$invalid" | .build/store > "$tmp/reply"; then exit 1; fi
    test ! -s "$tmp/reply"
done
printf 'Batch verification framing and limits passed.\n'
