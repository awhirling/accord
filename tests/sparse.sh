#!/bin/sh
# Spaced replacements in a large object share one verified whole base.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 1 ] || [ ! -x "$1" ]; then
    echo "Usage: $0 NATIVE_ACCORD" >&2
    exit 2
fi
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-sparse.XXXXXXXX")
work=$(CDPATH='' cd -P "$work" && pwd)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
reject() {
    if "$ac" "$@" > out 2> err; then exit 1; else test "$?" -eq 1; fi
    test ! -s out
    test -s err
}
patch_byte() { printf x | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }

mkdir db tree
dd if=/dev/zero of=original bs=1048577 count=1 2>/dev/null
base=$("$ac" put db original)
# Twelve intervening bytes save exactly the cost of the second format.
cp original tie
patch_byte tie 0
patch_byte tie 13
close=$("$ac" put db tie)
test "$(head -c 8 "db/objects/$close")" = ACCORDW1

# With 1,014 isolated bytes, the final run absorbs the last gap. Its
# 8,191-byte header and 1,023 bytes of literals cross the buffer boundary.
cp original many
awk 'BEGIN { for (i=0; i<1014; i++) printf "x%9s", "" }' |
    tr ' ' '\000' | dd of=many conv=notrunc 2>/dev/null
full=$("$ac" put db many)
test "$(wc -c < "db/objects/$full")" -eq 9214
"$ac" get db "$full" > recovered
cmp many recovered

# Merge the eight-byte gap, split the nine-byte gap and edit the last byte.
cp original tree/blob
for pos in 0 9 19 1048576; do patch_byte tree/blob "$pos"; done
key=$("$ac" put db tree/blob)
frame=db/objects/$key
{
    printf 'ACCORDS1\111%s\000\003\000\000\000' "$base"
    printf '\000\000\000\000\012\000\000\000'
    printf '\023\000\000\000\001\000\000\000'
    printf '\000\000\020\000\001\000\000\000'
    head -c 10 tree/blob
    printf xx
} > expected
cmp "$frame" expected
test "$("$ac" put db - < tree/blob)" = "$key"
snap=$("$ac" snapshot db tree --file blob)
"$ac" verify-store db --manifest > inventory

# Count, offsets, lengths and payload corruption must fail before any output.
chmod 600 "$frame"
for pos in 83 87 91 95 99 103 107 111; do
    cat expected > "$frame"
    printf '\377\377\377\377' | dd of="$frame" bs=1 seek="$pos" conv=notrunc 2>/dev/null
    reject get db "$key"
done
# The same bytes and frame length with an unnecessary split are invalid.
{
    head -c 83 expected
    printf '\004\000\000\000\000\000\000\000\001\000\000\000'
    printf '\011\000\000\000\001\000\000\000'
    dd if=expected bs=1 skip=95 count=16 2>/dev/null
    printf xxxx
} > "$frame"
reject get db "$key"
cat expected > "$frame"
mv "db/objects/$base" saved
cp original "db/objects/$base"
patch_byte "db/objects/$base" 0
reject get db "$key"
reject put db tree/blob
reject compact db broken
test ! -e broken
mv -f saved "db/objects/$base"

"$ac" compact db archive
mv db offline
"$ac" verify-store archive --expect inventory > report
cmp expected "archive/objects/$key"
"$ac" read archive "$snap" blob > recovered
cmp tree/blob recovered
echo 'Sparse large edits, invalid runs and independent recovery passed.'
