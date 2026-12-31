#!/bin/sh
# Check the whole store, including objects with no project pointing to them.
set -eu
umask 077
export LC_ALL=C
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-audit.XXXXXXXX")
work=$(CDPATH='' cd -P "$work" && pwd)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
reject() {
    if "$ac" verify-store "$@" > out 2> err; then
        echo "Unexpected verification success for $*" >&2
        exit 1
    fi
    test ! -s out
    test -s err
}
accept() {
    printf '{"objects":%d,"projects":%d}\n' "$2" "$3" > expected
    "$ac" verify-store "$1" > out 2> err
    cmp expected out
    test ! -s err
}
mkdir db tree
reject
reject absent
reject db extra
accept db 0 0
# Empty stores also have an unambiguous complete inventory.
"$ac" verify-store db --manifest > empty.list
printf 'accord-inventory 1\nend\n' | cmp - empty.list
"$ac" verify-store db --expect empty.list | cmp - expected
reject db --manifest extra
reject db --expect
reject db --expect missing
grep -Fq 'Could not open the inventory' err
reject db --expect db
ln -s empty.list symbolic
reject db --expect symbolic
test ! -e db/objects
mkdir db/objects
printf interrupted > db/objects/.stage-unused
accept db 0 0
"$ac" compact db empty-pack
accept empty-pack 0 0
touch db/objects/invalid
reject db
rm db/objects/invalid
mkdir db/objects/.checkpoints-invalid
reject db
rmdir db/objects/.checkpoints-invalid

# A same-length substitution in an independent put must be detected.
orphan=$(printf alone | "$ac" put db)
accept db 1 0
mv "db/objects/$orphan" saved
printf along > "db/objects/$orphan"
reject db
grep -Fq "$orphan" err
mv -f saved "db/objects/$orphan"

# Give a delta a missing base, then a corrupt base. Include a zero-byte
# object and a separate object too large to enter a pack.
dd if=/dev/zero of=base bs=8192 count=2 2>/dev/null
cp base edit
printf x | dd of=edit bs=1 seek=6100 conv=notrunc 2>/dev/null
a=$("$ac" put db base)
b=$("$ac" put db edit)
test "$(wc -c < "db/objects/$b")" -lt 200
mv "db/objects/$a" saved
reject db
grep -Fq "$b" err
cp edit "db/objects/$a"
reject db
grep -Fq "$a" err
grep -Fq "$b" err
mv -f saved "db/objects/$a"
"$ac" put db < /dev/null > empty
dd if=/dev/zero of=large bs=1048576 count=1 2>/dev/null
printf z >> large
large=$("$ac" put db large)
accept db 5 0

# Cross two six-key rows. The wide key starts alone and moves across
# each boundary as the small section grows. No padding may appear in a list.
mkdir spans
echo "$large" > keys
mkdir spans/objects
cp "db/objects/$large" "spans/objects/$large"
for n in 0 1 2 3 4 5 6 7 8 9 10 11 12; do
    if [ "$n" -ne 0 ]; then printf '%s' "$n" | "$ac" put spans >> keys; fi
    {
        printf 'accord-inventory 1\n'
        sort -k2,2 -k1,1n keys
        printf 'end\n'
    } > ordered
    "$ac" verify-store spans --manifest > actual
    cmp ordered actual
    "$ac" verify-store spans --expect ordered > out
    printf '{"objects":%d,"projects":0}\n' "$((n+1))" | cmp - out
done

# Use two catalogs, one crossing the scratch record boundary. A receipt
# that leaves the head unchanged still has to pass a full replay.
author=$("$ac" id)
project=$("$ac" id)
other=$("$ac" id)
printf 'old data' > tree/file
old=$("$ac" snapshot db tree --file file)
current=$("$ac" snapshot db tree)
save() {
    "$ac" checkpoint db "$1" "$2" --parent "$3" --author "$author" \
        --event "$("$ac" id)" > receipt
}
save "$project" "$old" none
head=$("$ac" head db "$project")
for i in 1 2 3 4 5 6; do save "$project" "$old" "$head"; done
save "$project" "$current" "$head"
save "$other" "$current" none
catalog=db/objects/.checkpoints-$project/catalog
test "$(wc -c < "$catalog")" -gt 512
count=$(find db/objects -type f -name '[0-9]*' | wc -l)
find db -type f -exec cksum {} + | sort > before
accept db "$count" 2
# Assemble the inventory independently from loose filenames and catalogs.
{
    printf 'accord-inventory 1\n'
    (cd db/objects && printf '%s\n' [0-9]* | sort -k2,2 -k1,1n)
    for d in db/objects/.checkpoints-@*; do
        printf '%s ' "${d##*.checkpoints-}"
        head -n 1 "$d/catalog"
    done
    printf 'end\n'
} > known
"$ac" verify-store db --manifest > observed
cmp known observed
"$ac" verify-store db --expect known | cmp - expected
sed '$d' known > short
reject db --expect short
grep -Fq "line $((count + 4))." err
# Number the first mismatched line, including the header, objects, both
# projects and terminator. Never echo bytes from the comparison file.
for line in 1 2 7 "$((count + 1))" "$((count + 2))" "$((count + 3))" "$((count + 4))"; do
    sed "${line}s/^/wrong-/" known > changed
    reject db --expect changed
    grep -Fq "line $line." err
    if grep -Fq wrong- err; then exit 1; fi
done
{ cat known; printf '\0'; } > extra
reject db --expect extra
grep -Fq 'extra data after the last line' err
reject db --expect empty.list

# An object or project can vanish without leaving a dangling reference.
# A self-contained store still verifies, but no longer matches the backup.
mv "db/objects/$orphan" saved
accept db "$((count-1))" 2
substitute=$(printf other | "$ac" put db)
accept db "$count" 2
reject db --expect known
rm "db/objects/$substitute"
mv saved "db/objects/$orphan"
mv "db/objects/.checkpoints-$other" saved-project
accept db "$count" 1
reject db --expect known
mv saved-project "db/objects/.checkpoints-$other"
find db -type f -exec cksum {} + | sort > after
cmp before after

# Missing historical data must fail even with a warm project cache.
mv "db/objects/$old" saved
reject db --manifest
reject db --expect known
reject db
grep -Fq "$old" err
grep -Fq "$project" err
mv saved "db/objects/$old"
mv "$catalog" saved
reject db
grep -Fq "$project" err
# Recompute the checksum over a semantically invalid duplicate event.
{ tail -n +2 saved; sed -n '4p' saved; } > rows
{ "$ac" key rows; cat rows; } > "$catalog"
reject db --manifest
reject db --expect known
grep -Fq "$project" err
reject db
grep -Fq "$project" err
mv -f saved "$catalog"
accept db "$count" 2

# A fresh packed copy starts without a private marker. A subsequent
# history check must still replay every event after auditing the store.
"$ac" compact db 'packed copy'
p='packed copy'
"$ac" usage "$p" | grep -Eq '"packed_deltas":[1-9]'
accept "$p" "$count" 2
"$ac" verify-store "$p" --expect known | cmp - expected
"$ac" verify-store "$p" --manifest | cmp - known
"$ac" verify-history "$p" "$project" > report
grep -Fq '"reused":0,"replayed":8' report
printf extra | "$ac" put "$p" > added
accept "$p" "$((count+1))" 2
reject "$p" --expect known
"$ac" verify-store "$p" --manifest > mixed
"$ac" compact "$p" combined
"$ac" verify-store combined --expect mixed | cmp - expected
# A loose file cannot shadow an entry in the pack.
cp "db/objects/$orphan" "$p/objects/$orphan"
reject "$p"
rm "$p/objects/$orphan"
mv "$p/objects/$large" saved
printf broken > "$p/objects/$large"
reject "$p"
grep -Fq "$large" err
mv -f saved "$p/objects/$large"
for file in .pack-index .pack-data; do
    mv "$p/objects/$file" saved
    reject "$p"
    mv saved "$p/objects/$file"
done
# Exercise more projects than there are available pairs of pack handles.
i=0
while test "$i" -lt 16; do
    save "$("$ac" id)" "$current" none
    i=$((i+1))
done
(
    ulimit -n 24
    "$ac" compact db many
    "$ac" projects many > first
    "$ac" compact many repacked
    "$ac" projects repacked > second
    cmp first second
    "$ac" verify-store repacked > report
    grep -Fq '"projects":18}' report
)
# Damage a packed payload without changing the index or its extents.
data=$p/objects/.pack-data
chmod 600 "$data"
printf '\377' | dd of="$data" bs=1 conv=notrunc 2>/dev/null
reject "$p"
grep -Eq '[0-9]+ h[0-9a-f]{64}' err
echo 'Store counts, independent objects, packed data and full history replay passed.'
