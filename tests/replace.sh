#!/bin/sh
# Changing a single path should reproduce the key of a fresh full capture.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-replace.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
db=$work/store
tree=$work/tree
mkdir -p "$db" "$tree/src"
snapshot() {
    ./accord snapshot "$db" "$tree" --source src/first --source src/last \
        --file 'a binary' --file src/run --file z
}
reject() {
    if ./accord replace "$db" "$@" > "$work/out" 2> "$work/err"; then
        echo "Unexpected replacement of $2" >&2
        exit 1
    fi
    test ! -s "$work/out"
    test -s "$work/err"
}
printf '\000\377' > "$tree/a binary"
sed -n '1,3p' tests/flip.apace > "$tree/src/first"
sed -n '1p;4p' tests/flip.apace > "$tree/src/last"
printf 'v1' > "$tree/src/run"
chmod 700 "$tree/src/run"
: > "$tree/z"
original=$(snapshot)
project=$(./accord id)
./accord checkpoint "$db" "$project" "$original" --parent none \
    --author "$(./accord id)" --event "$(./accord id)" > "$work/receipt"
head=$(./accord head "$db" "$project")

# Length changes in the first, middle and last entries move all later offsets.
printf 'a longer file\nwith\000bytes' > "$tree/a binary"
first=$(./accord replace "$db" "$original" 'a binary' "$tree/a binary")
test "$first" = "$(snapshot)"
cp "$tree/src/first" "$work/before"
{ printf '\n'; sed 's/(label invert)/(label complement)/' "$work/before"; printf '\n'; } > "$tree/src/first"
second=$(./accord replace "$db" "$first" src/first - < "$tree/src/first")
test "$second" = "$(snapshot)"
test "$first" = "$(./accord replace "$db" "$second" src/first "$work/before")"
: > "$tree/src/run"
third=$(./accord replace "$db" "$second" src/run < /dev/null)
test "$third" = "$(snapshot)"
printf 'end' > "$tree/z"
last=$(./accord replace "$db" "$third" z "$tree/z")
test "$last" = "$(snapshot)"
test "$last" = "$(./accord replace "$db" "$last" z "$tree/z")"
./accord checkout "$db" "$last" "$work/result"
diff -r "$tree" "$work/result"
test -x "$work/result/src/run"
test ! -x "$work/result/z"
test "$(./accord head "$db" "$project")" = "$head"
./accord read "$db" "$original" src/first > "$work/recovered"
cmp "$work/before" "$work/recovered"

# All managed sources are parsed together. A missing target, duplicate ID,
# invalid source, oversize input or missing file cannot yield a candidate.
printf '(apace 0)\n' > "$work/header"
reject "$original" src/first "$work/header"
reject "$original" src/last tests/flip.apace
reject "$original" src/first "$tree/a binary"
reject "$original" src/first < /dev/null
reject "$original" src/first "$work/missing"
reject "$original" absent "$tree/z"
reject "$original" ../z "$tree/z"
dd if=/dev/zero of="$work/oversize" bs=1048576 count=1 2>/dev/null
printf x >> "$work/oversize"
reject "$original" src/first "$work/oversize"
test "$(./accord head "$db" "$project")" = "$head"

# Repeat against a packed store. Another missing dependency blocks the edit.
./accord compact "$db" "$work/packed"
test "$second" = "$(./accord replace "$work/packed" "$first" src/first "$tree/src/first")"
old=$(printf v1 | ./accord key)
rm "$db/objects/$old"
reject "$original" z "$tree/z"
grep -Fq "$old" "$work/err"
echo 'Single-file replacements matched full captures and left history unchanged.'
