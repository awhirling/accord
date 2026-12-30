#!/bin/sh
# List every published history without creating a cache or altering the store.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-inventory.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
db="$work/local store"
mkdir "$db" "$work/tree"
reject() {
    if ./accord projects "$@" > "$work/out" 2> "$work/error"; then
        echo "Unexpected inventory success for $*" >&2
        exit 1
    fi
    test ! -s "$work/out"
    test -s "$work/error"
}
reject
reject "$work/absent"
reject "$db" --full
test "$(./accord projects "$db")" = '[]'
test ! -e "$db/objects"
empty=$(./accord snapshot "$db" "$work/tree")
mkdir "$db/objects/.stage-history-unused"
test "$(./accord projects "$db")" = '[]'

author=$(./accord id)
save() {
    ./accord checkpoint "$db" "$1" "$2" --parent "$3" --author "$author" \
        --event "$(./accord id)" > "$work/receipt"
    ./accord head "$db" "$1"
}
a=@0000000000000000000000000000000a
b=@0000000000000000000000000000000b
c=@f000000000000000000000000000000a
printf 'last\000' > "$work/tree/file"
snap=$(./accord snapshot "$db" "$work/tree" --file file)
late=$(save "$c" "$snap" none)
first=$(save "$a" "$empty" none)
test "$(save "$a" "$empty" "$first")" = "$first"
initial=$(save "$b" "$empty" none)
middle=$(save "$b" "$snap" "$initial")
./accord restore "$db" "$b" "$initial" \
    --parent "$middle" --author "$author" --event "$(./accord id)" > "$work/restore"
middle=$(./accord head "$db" "$b")
row() { printf '{"project":"%s","head":"%s","events":%s,"revisions":%s}' "$@"; }
printf '[%s,%s,%s]\n' "$(row "$a" "$first" 2 1)" "$(row "$b" "$middle" 3 3)" \
    "$(row "$c" "$late" 1 1)" > "$work/expected"
./accord projects "$db" > "$work/list"
cmp "$work/list" "$work/expected"

# A broken last project must prevent even the first row from reaching stdout.
dir="$db/objects/.checkpoints-$c"
mv "$dir/catalog" "$work/saved"
reject "$db"
grep -Fq "$c" "$work/error"
mv "$work/saved" "$dir/catalog"
mv "$db/objects/$late" "$work/record"
reject "$db"
grep -Fq "$c" "$work/error"
mv "$work/record" "$db/objects/$late"
mv "$dir" "$work/project"
ln -s "$work/project" "$dir"
reject "$db"
rm "$dir"
mv "$work/project" "$dir"
mkdir "$db/objects/.checkpoints-bad"
reject "$db"
rmdir "$db/objects/.checkpoints-bad"
./accord projects "$db" > "$work/list"
cmp "$work/list" "$work/expected"
echo 'Sorted project heads, receipts, restore and incomplete inventory rejection passed.'
