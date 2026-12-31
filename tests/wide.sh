#!/bin/sh
# Verify automatic differences on ordinary files and notes over 1 MiB.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 1 ] || [ ! -x "$1" ]; then
    echo "Usage: $0 NATIVE_ACCORD" >&2
    exit 2
fi
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-wide.XXXXXXXX")
work=$(CDPATH='' cd -P "$work" && pwd)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
reject() {
    if "$ac" "$@" > out 2> err; then
        echo "Unexpected success for $*" >&2
        exit 1
    else
        test "$?" -eq 1
    fi
    test ! -s out
    test -s err
}
check() {
    test "$("$ac" key "$3")" = "$2"
    "$ac" get "$1" "$2" > actual
    cmp "$3" actual
}
mkdir db tree
# The first word of a whole file may be the frame magic.
dd if=/dev/zero of=zeros bs=1048576 count=1 2>/dev/null
{ printf ACCORDW1; cat zeros; printf Z; } > original
base=$("$ac" put db original)
cmp original "db/objects/$base"
cp original change
printf '\377' | dd of=change bs=1 seek=65537 conv=notrunc 2>/dev/null
"$ac" put db change > one &
first=$!
"$ac" put db change > two &
second=$!
wait "$first"
wait "$second"
cmp one two
key=$(cat one)
frame=db/objects/$key
# 73 bytes of base key, one padding byte, 65537 common leading bytes,
# 983047 common trailing bytes and one binary replacement.
{
    printf 'ACCORDW1\111%s\000' "$base"
    printf '\001\000\001\000\007\000\017\000\377'
} > expected
cmp expected "$frame"
test "$("$ac" put db - < change)" = "$key"
check db "$key" change

# Insert at the start, delete the last byte and extend a repeated run.
{ printf '\000\377'; cat original; } > insert
head -c 1048584 original > delete
{ cat original; printf Z; } > append
added=$("$ac" put db insert)
removed=$("$ac" put db delete)
last=$("$ac" put db append)
test "$(wc -c < "db/objects/$added")" -eq 93
test "$(wc -c < "db/objects/$removed")" -eq 91
check db "$added" insert
check db "$removed" delete
check db "$last" append
"$ac" usage db | grep -Fq '"objects":5,"loose_whole":1,"loose_deltas":4'

# A non-maximal prefix could decode to the right bytes. Refuse it anyway.
mv "db/objects/$last" canonical
cat canonical > "db/objects/$last"
printf '\010\000\020\000\001\000\000\000' |
    dd of="db/objects/$last" bs=1 seek=83 conv=notrunc 2>/dev/null
reject get db "$last"
mv -f canonical "db/objects/$last"

# Omit the base, corrupt a byte that the delta replaces, or supply a
# different frame in place of the entire base. None may produce output.
mv "db/objects/$base" clean
reject get db "$key"
reject put db change
reject verify-store db
reject compact db broken
test ! -e broken
ln -s "$work/clean" "db/objects/$base"
reject get db "$key"
rm "db/objects/$base"
cp change "db/objects/$base"
reject get db "$key"
reject verify db "$key"
reject put db change
cp expected "db/objects/$base"
reject get db "$key"
mv -f clean "db/objects/$base"

# Header, key width, padding, both copy lengths and literal bytes.
chmod 600 "$frame"
for pos in 0 8 82 83 87 91; do
    cat expected > "$frame"
    case $pos in
        83|87) printf '\377\377\377\377' ;;
        *) printf '\376' ;;
    esac | dd of="$frame" bs=1 seek="$pos" conv=notrunc 2>/dev/null
    reject get db "$key"
done
head -c 91 expected > "$frame"
reject get db "$key"
{ cat expected; printf x; } > "$frame"
reject get db "$key"
cat expected > "$frame"
chmod 400 "$frame"
rm db/objects/.base-*
check db "$key" change

# Include the large object in a project and use another delta as its note.
cp change tree/blob
chmod 700 tree/blob
snap=$("$ac" snapshot db tree --file blob)
project=$("$ac" id)
set -- "$project" "$snap" --parent none --event "$("$ac" id)" --author "$("$ac" id)"
"$ac" checkpoint db "$@" --note insert > receipt
"$ac" verify-store db --manifest > inventory
"$ac" compact db archive
"$ac" verify-store archive --expect inventory > report
cmp expected "archive/objects/$key"
chmod 600 "db/objects/$base"
printf x > "db/objects/$base"
mv db offline
"$ac" checkout archive "$snap" restored
cmp restored/blob change
test -x restored/blob
"$ac" checkpoint archive "$@" --note - < insert > retry
cmp receipt retry
"$ac" verify-history archive "$project" --full > report
# Fresh writes alongside the pack can still find a whole large base.
{ cat original; printf '\377'; } > next
fresh=$("$ac" put archive next)
test "$(wc -c < "archive/objects/$fresh")" -eq 92
check archive "$fresh" next

# A hint must be a whole object and must verify. A stale hint can cost
# space but cannot make a writer publish an unreadable frame.
printf %s "$key" > archive/objects/.base-w0
{ cat original; printf '\001'; } > fallback
whole=$("$ac" put archive fallback)
cmp fallback "archive/objects/$whole"

# A 107-byte shared prefix pays for 91 header bytes and saves exactly
# 16 bytes. One byte less must remain whole, even with valid copy lengths.
mkdir threshold
"$ac" put threshold original > reference
cp original marginal
printf x | dd of=marginal bs=1 seek=107 conv=notrunc 2>/dev/null
printf y | dd of=marginal bs=1 seek=1048584 conv=notrunc 2>/dev/null
small=$("$ac" put threshold marginal)
test "$(wc -c < "threshold/objects/$small")" -eq 1048569
check threshold "$small" marginal
printf x | dd of=marginal bs=1 seek=106 conv=notrunc 2>/dev/null
plain=$("$ac" put threshold marginal)
cmp marginal "threshold/objects/$plain"
rm "threshold/objects/$plain"
{
    printf 'ACCORDW1\111%s\000' "$base"
    printf '\152\000\000\000\000\000\000\000'
    tail -c +107 marginal
} > "threshold/objects/$plain"
reject get threshold "$plain"

# Check both the largest key and the logical byte limit on the pipe.
mkdir maximum
dd if=/dev/zero bs=1048576 count=16 of=full 2>/dev/null
"$ac" put maximum full > original-key
printf '\377' | dd of=full bs=1 seek=16777215 conv=notrunc 2>/dev/null
max=$("$ac" put maximum - < full)
test "$(wc -c < "maximum/objects/$max")" -eq 92
check maximum "$max" full
{ cat full; printf x; } | reject put maximum -
echo 'Large binary differences, competing writers, independent copies and malformed frames passed.'
