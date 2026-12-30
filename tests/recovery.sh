#!/bin/sh
# Exercise the same storage adapter with test-only hard exits. No staging
# cleanup or normal exit handlers run at a simulated interruption.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-recovery.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/store"
mkdir "$db"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -DACCORD_TEST_CRASH \
    host.c files.c record.c snapshot.c compare.c catalog.c history.c verification.c -o "$tmp/interrupt"
p=$(./accord id)
a=$(./accord id)
s0=$(./accord snapshot "$db" .)
s1=$(./accord snapshot "$db" . --file tests/flip.apace)
e=$(./accord id)
reject() {
    if ./accord "$@" > "$tmp/out" 2> "$tmp/error"; then
        echo "Unexpected recovery success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/out"
    test -s "$tmp/error"
}
interrupt() {
    rc=0
    ACCORD_TEST_CRASH=$1 "$tmp/interrupt" .build/graph .build/store .build/compare .build/history \
        checkpoint "$db" "$p" "$s" --parent "$parent" --event "$e" --author "$a" \
        --note "$tmp/note" > "$tmp/lost" || rc=$?
    test "$rc" -eq 86
    test ! -s "$tmp/lost"
}
retry() {
    ./accord checkpoint "$db" "$p" "$s" --parent "$parent" --event "$e" --author "$a" \
        --note "$tmp/note"
}
check_lost_reply() {
    interrupt "$1"
    ./accord receipt "$db" "$p" "$e" > "$tmp/receipt"
    retry > "$tmp/retry"
    cmp "$tmp/receipt" "$tmp/retry"
}
s=$s0
parent=none
printf 'root' > "$tmp/note"
interrupt before-rename
test "$(./accord head "$db" "$p")" = none
reject receipt "$db" "$p" "$e"
check_lost_reply renamed
r0=$(./accord head "$db" "$p")
test "$r0" != none
s=$s1
parent=$r0
e=$(./accord id)
printf 'edit' > "$tmp/note"
for step in note record staged before-rename; do
    interrupt "$step"
    test "$(./accord head "$db" "$p")" = "$r0"
    reject receipt "$db" "$p" "$e"
done
check_lost_reply renamed
r1=$(./accord head "$db" "$p")
test "$r0" != "$r1"
test "$(./accord resolve "$db" "$p" "$r1")" = "$s1"
parent=$r1
e=$(./accord id)
printf 'unchanged' > "$tmp/note"
check_lost_reply synced
grep -Fq '"status":"unchanged"' "$tmp/retry"
test "$(./accord head "$db" "$p")" = "$r1"
test "$(./accord log "$db" "$p" | wc -l)" -eq 2
printf 'Interrupted root, staged objects, catalog replacement and lost replies passed.\n'

# Damage must block reads and writes. Never elect an orphan or fall back
# to a previous revision, even if every referenced object still exists.
dir="$db/objects/.checkpoints-$p"
file="$dir/catalog"
reject snapshot "$db" "$dir" --file catalog
reject checkout "$db" "$s1" "$dir/recovered"
mv "$file" "$tmp/good"
reject head "$db" "$p"
reject checkpoint "$db" "$p" "$s0" --event "$(./accord id)" --author "$a" --parent none
ln -s "$tmp/good" "$file"
reject log "$db" "$p"
rm "$file"
sed '$d' "$tmp/good" > "$file"
reject head "$db" "$p"
reject checkpoint "$db" "$p" "$s0" --event "$(./accord id)" --author "$a" --parent "$r1"
# Build internally checksummed catalogs with invalid histories.
catalog() {
    {
        printf '(checkpoints 0 %s)\n' "$p"
        printf '%s\n' "$@"
    } > "$tmp/body"
    { ./accord key "$tmp/body"; cat "$tmp/body"; } > "$file"
    reject log "$db" "$p"
}
catalog "$r1"
catalog "$r0" "$r1" "$r0"
modify() { ./accord get "$db" "$1" | sed "$2" | ./accord put "$db"; }
catalog "$(modify "$r0" "s/$p/$a/")"
catalog "$(modify "$r0" 's/(checkpoint /(accepted /')"
catalog "$(modify "$r0" 's/(start)/(edit)/')"
catalog "$r0" "$(modify "$r1" "s/$s1/$s0/")"
catalog "$r0" "$r1" "$(modify "$r1" "s/$r0/$r1/;s/(edit)/(restore $r0)/;s/(event @[^)]*)/(event $(./accord id))/")"
rm "$file"
mv "$tmp/good" "$file"
for object in "$r0" "$(printf 'root' | ./accord key)" "$(./accord key tests/flip.apace)"; do
    mv "$db/objects/$object" "$tmp/held"
    reject log "$db" "$p"
    grep -Fq "$object" "$tmp/error"
    reject checkpoint "$db" "$p" "$s0" --event "$(./accord id)" --parent "$r1" --author "$a"
    mv "$tmp/held" "$db/objects/$object"
done
test "$(./accord head "$db" "$p")" = "$r1"
printf 'Missing, damaged and inconsistent history rejection passed.\n'
