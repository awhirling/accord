#!/bin/sh
# Verify public operations against complete, delta, packed and mixed stores.
set -eu
umask 077
export LC_ALL=C
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-storage.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
mkdir db tree
reject() {
    if "$ac" "$@" > out 2> err; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
    test ! -s out && test -s err || exit 1
}
get() {
    "$ac" get "$1" "$2" > result
    cmp result "$3"
    test "$("$ac" verify "$1" "$2")" = "$2" || exit 1
}
"$ac" usage db > unused
grep -Fq '"objects":0,' unused
test ! -e db/objects
reject usage no-such-store
# Start without store metadata. A whole binary can start with the magic bytes.
mkdir db/objects
{ printf ACCORDD1; dd if=/dev/zero bs=8192 count=2 2>/dev/null; } > a
cp a b
printf '\377' | dd of=b bs=1 seek=8102 conv=notrunc 2>/dev/null
ka=$("$ac" put db a)
kb=$("$ac" put db b)
test "$(wc -c < "db/objects/$kb")" -lt 200
test "$("$ac" put db b)" = "$kb"
get db "$ka" a
get db "$kb" b
"$ac" usage db | grep -Fq '"objects":2,"loose_whole":1,"loose_deltas":1'
rm db/objects/.base-*
get db "$kb" b
# A base must verify even when the damaged byte was replaced by an insert.
mv "db/objects/$ka" clean
cp b "db/objects/$ka"
reject get db "$kb"
reject verify db "$kb"
reject put db b
reject compact db failed
test ! -e failed
mv -f clean "db/objects/$ka"
cp -p "db/objects/$kb" frame
chmod 600 "db/objects/$kb"
printf x >> "db/objects/$kb"
reject get db "$kb"
mv -f frame "db/objects/$kb"
get db "$kb" b
# A malformed index entry must not be mistaken for an absent key on a retry.
mkdir singleton
"$ac" put singleton a > single
"$ac" compact singleton one
idx=one/objects/.pack-index
chmod 600 "$idx"
printf '\003' | dd of="$idx" bs=1 seek=60 conv=notrunc 2>/dev/null
reject get one "$ka"
reject put one a
reject compact one unsafe
test ! -e "one/objects/$ka"
# Interleaved edits to files with a shared header should reuse their own bases.
mkdir scripts
i=0
for edit in A1 B1 A2 B2 A3 B3; do
    awk -v edit="$edit" 'BEGIN {
        print "#!/bin/sh"
        for (i=0; i<2048; i++) printf "%s", substr(edit,1,1)
        print edit
    }' > "$edit"
    key=$("$ac" put scripts "$edit")
    touch -t "202601010000.0$i" "scripts/objects/$key"
    i=$((i + 1))
done
"$ac" verify-store scripts --manifest > inventory
"$ac" compact scripts compressed
"$ac" compact compressed recompressed
for copy in compressed recompressed; do
    test "$(wc -c < "$copy/objects/.pack-data")" -lt 6144
    "$ac" verify-store "$copy" --expect inventory > checked
done
# Include a standalone snapshot, an empty object and a file above the pack limit.
cp a tree/blob
chmod 700 tree/blob
snap=$("$ac" snapshot db tree --file blob)
blank=$("$ac" put db < /dev/null)
dd if=/dev/zero of=large bs=1048576 count=1 2>/dev/null
printf z >> large
big=$("$ac" put db large)
cp large changed
printf '\377' | dd of=changed bs=1 seek=65537 conv=notrunc 2>/dev/null
wide=$("$ac" put db changed)
test "$(wc -c < "db/objects/$wide")" -eq 92
project=$("$ac" id)
author=$("$ac" id)
event=$("$ac" id)
empty=$("$ac" snapshot db tree)
"$ac" checkpoint db "$project" "$empty" --parent none --author "$author" --event "$("$ac" id)" > first
head=$("$ac" head db "$project")
submit() {
    "$ac" checkpoint "$1" "$project" "$empty" --parent "$head" --author "$author" --event "$event"
}
submit db > receipt
"$ac" log db "$project" > original
"$ac" usage db > before
reject compact db db/nested
reject compact db tree
test ! -e db/nested
cmp tree/blob a
# An interrupted write cannot publish a partial pack.
(
    trap '' XFSZ
    ulimit -f 1
    reject compact db partial
)
test ! -e partial
set -- .accord-pack-new-*
test ! -e "$1"
"$ac" compact db packed
reject compact db packed
"$ac" usage db > after
cmp before after
test ! -e "packed/objects/$kb"
test -f "packed/objects/$big"
"$ac" usage packed > measured
grep -Fq '"loose_whole":1,"loose_deltas":1' measured
grep -Eq '"packed_deltas":[1-9]' measured
# No dependency on the source directory, including its advisory hints.
mv db offline
mv packed 'moved store'
p='moved store'
get "$p" "$big" large
test "$(wc -c < "$p/objects/$wide")" -eq 92
get "$p" "$wide" changed
get "$p" "$ka" a
get "$p" "$kb" b
get "$p" "$blank" /dev/null
"$ac" checkout "$p" "$snap" exported
test -x exported/blob
cmp exported/blob a
"$ac" verify-history "$p" "$project" --full > full
"$ac" verify-history "$p" "$project" > cached
"$ac" receipt "$p" "$project" "$event" > actual
cmp actual receipt
submit "$p" > retry
cmp retry receipt
test "$("$ac" put "$p" a)" = "$ka"
test ! -e "$p/objects/$ka"
"$ac" log "$p" "$project" > moved
cmp original moved
# Broken pack files block verification, including hits in the history cache.
for name in .pack-index .pack-data; do
    file="$p/objects/$name"
    mv "$file" intact
    ln -s "$work/intact" "$file"
    reject get "$p" "$kb"
    reject usage "$p"
    reject put "$p" a
    rm "$file"
    head -c 8 intact > "$file"
    reject get "$p" "$kb"
    reject verify-history "$p" "$project"
    reject compact "$p" broken
    test ! -e broken
    mv -f intact "$file"
done
# Mix fresh objects with the original pack and pack the result again.
printf '\002' >> b
extra=$("$ac" put "$p" b)
"$ac" checkpoint "$p" "$project" "$snap" --parent "$head" --author "$author" --event "$("$ac" id)" > edit
tip=$("$ac" head "$p" "$project")
"$ac" compact "$p" second
get second "$extra" b
get second "$ka" a
"$ac" verify-history second "$project" --full > checked
"$ac" restore second "$project" "$head" --parent "$tip" --author "$author" --event "$("$ac" id)" > restored
"$ac" receipt second "$project" "$event" > repeated
submit second > replayed
cmp repeated replayed
grep -Fq "$event" repeated
grep -Fq "$head" repeated
test "$("$ac" resolve second "$project" "$("$ac" head second "$project")")" = "$empty"
echo 'Automatic differences, packed copies, mixed writes, interrupted publication and recovery passed.'
