#!/bin/sh
# Run from any directory after building Accord.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-tests.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/store with spaces"
mkdir "$db"

reject() {
    if ./accord "$@" > "$tmp/unexpected" 2> "$tmp/error"; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/unexpected"
    test -s "$tmp/error"
}

reference() {
    if command -v sha256sum >/dev/null; then
        digest=$(sha256sum < "$1")
    else
        digest=$(shasum -a 256 < "$1")
    fi
    printf '%s h%s\n' "$(wc -c < "$1" | tr -d ' ')" "${digest%% *}"
}

check_file() {
    expected=$(reference "$1")
    actual=$(./accord put "$db" "$1")
    test "$actual" = "$expected"
    ./accord get "$db" "$actual" > "$tmp/output"
    cmp "$1" "$tmp/output"
}

# Both streams and regular files preserve every byte. Empty is an object.
empty='0 he3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
abc='3 hba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
test "$(./accord put "$db" < /dev/null)" = "$empty"
./accord get "$db" "$empty" > "$tmp/empty"
test ! -s "$tmp/empty"
test "$(printf abc | ./accord key -)" = "$abc"
reject get "$db" "$abc"
test "$(printf abc | ./accord put "$db")" = "$abc"
test "$(./accord verify "$db" "$abc" <&-)" = "$abc"
printf '\000\377\r\n\000\001\012\200' > "$tmp/raw"
check_file "$tmp/raw"
printf 'replacement' > "$tmp/raw"
./accord get "$db" "$actual" > "$tmp/output"
printf '\000\377\r\n\000\001\012\200' > "$tmp/original"
cmp "$tmp/original" "$tmp/output"

# Exercise both padding cases and decimal width changes.
for n in 1 9 10 55 56 57 63 64 65 99 100 119 120 127 128 129 999 1000; do
    dd if=store.apace of="$tmp/prefix" bs=1 count="$n" 2>/dev/null
    check_file "$tmp/prefix"
done
reject key "$tmp"
ln -s "$tmp/original" "$tmp/link"
reject put "$db" "$tmp/link"
mkfifo "$tmp/fifo"
reject put "$db" "$tmp/fifo"
for invalid in '' '3' '../outside' "0$abc" "${abc%?}" "${abc}0" "${abc%?}G" \
    "3  ${abc#* }" "3 H${abc#*h}" "16777217 ${abc#* }" "3 ${abc#*h}/"; do
    reject get "$db" "$invalid"
    grep -q 'invalid object key' "$tmp/error"
done

# Eight simultaneous creators must all receive the same object. A later
# duplicate must leave even the inode of that object unchanged.
race="$tmp/concurrent"
mkdir "$race"
target=$(reference store.apace)
pids=''
for i in 1 2 3 4 5 6 7 8; do
    ./accord put "$race" store.apace > "$tmp/result$i" &
    pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done
for result in "$tmp"/result*; do test "$(cat "$result")" = "$target"; done
test "$(find "$race/objects" -type f ! -name ".base-*" | wc -l)" -eq 1
ln "$race/objects/$target" "$tmp/pinned"
test "$(./accord put "$race" store.apace)" = "$target"
test "$tmp/pinned" -ef "$race/objects/$target"
./accord get "$race" "$target" > "$tmp/output"
cmp store.apace "$tmp/output"

# An existing wrong object must never be served, silently replaced or
# followed through a link. Simulate damage on a disposable store.
object="$db/objects/$abc"
chmod 600 "$object"
printf abd > "$object"
reject get "$db" "$abc"
reject verify "$db" "$abc"
printf abc > "$tmp/abc"
reject put "$db" "$tmp/abc"
test "$(cat "$object")" = abd
printf ab > "$object"
reject get "$db" "$abc"
rm "$object"
ln -s "$tmp/abc" "$object"
reject get "$db" "$abc"
reject put "$db" "$tmp/abc"
test -L "$object"
rm "$object"
mkfifo "$object"
reject get "$db" "$abc"
reject put "$db" "$tmp/abc"
rm "$object"
mkdir "$object"
reject get "$db" "$abc"
reject put "$db" "$tmp/abc"
mkdir "$tmp/bad"
ln -s "$db/objects" "$tmp/bad/objects"
reject put "$tmp/bad" store.apace
reject get "$tmp/bad" "$empty"

# A short object may require a base one byte beyond the small reader.
# Check the same bytes as a whole object and as a difference.
mkdir "$tmp/tiny" "$tmp/shortdelta"
{ printf ACCORDD1; dd if=/dev/zero bs=8184 count=1 2>/dev/null; } > "$tmp/block"
{ cat "$tmp/block"; printf x; } > "$tmp/larger"
large=$(./accord put "$tmp/shortdelta" "$tmp/larger")
small=$(./accord put "$tmp/shortdelta" "$tmp/block")
test "$(wc -c < "$tmp/shortdelta/objects/$small")" -lt 8192
test "$(./accord put "$tmp/tiny" "$tmp/block")" = "$small"
for copy in tiny shortdelta; do
    ./accord get "$tmp/$copy" "$small" > "$tmp/output"
    cmp "$tmp/block" "$tmp/output"
done
chmod 600 "$tmp/shortdelta/objects/$large"
printf y | dd of="$tmp/shortdelta/objects/$large" bs=1 seek=8192 conv=notrunc 2>/dev/null
reject get "$tmp/shortdelta" "$small"

# Force a partial staging write. No key or partial object can escape.
limited="$tmp/limited"
mkdir "$limited"
(
    trap '' XFSZ
    ulimit -f 1
    reject put "$limited" store.apace
    grep -q 'write:' "$tmp/error"
)
test "$(find "$limited/objects" -type f | wc -l)" -eq 0
reject get "$limited" "$target"
printf invalid > "$limited/objects/.stage-orphan"
test "$(./accord put "$limited" store.apace)" = "$target"
reject get "$limited" .stage-orphan
./accord get "$limited" "$target" > "$tmp/output"
cmp store.apace "$tmp/output"

# The capacity is inclusive. Never save a truncated prefix on overflow.
dd if=/dev/zero of="$tmp/full" bs=1048576 count=16 2>/dev/null
check_file "$tmp/full"
printf x >> "$tmp/full"
reject put "$db" "$tmp/full"
reject key - < "$tmp/full"
printf 'Object keys, round trips, concurrent writes, corruption, failed writes and limits passed.\n'
sh docs/fixtures/repository/check.sh
sh tests/snapshots.sh
sh tests/replace.sh
sh tests/apply-program.sh
sh tests/comparison.sh
sh tests/bytes.sh
sh tests/history.sh
sh tests/inventory.sh
sh tests/storage.sh .build/accord
sh tests/audit.sh .build/accord

tools=$(tools/installed.sh)
tools/compile.sh "$tools" --source > "$tmp/all.apace"
APACE_AUTHOR_BUILD="$tools/lib" "$tools/lib/apace-author" canon "$tmp/all.apace" > "$tmp/round"
cmp "$tmp/all.apace" "$tmp/round"
sh tests/recovery.sh "$tools" "$tmp/all.apace" .build/accord
tools/compile.sh "$tools" "$tmp/one"
tools/compile.sh "$tools" "$tmp/two"
# Grow and rehash the actual definition table, then reuse its storage
# for a fresh project. The first 257 IDs collide deliberately.
(
    export APACE_AUTHOR_BUILD="$tools/lib"
    author=$tools/lib/apace-author
    # Compile the independent codec test with only the codec and entry.
    # Its full-size test vectors each need a separate 1 MiB buffer.
    {
        echo '(apace 0)'
        cat "$tools/lib/library.apace" src/pack-delta.apace
    } > "$tmp/codec.apace"
    for probe in identities delta key-parts base-cache pack-index pack-versions fingerprint index-limit index-pages path-order; do
        program=$tmp/all.apace
        entry=hist_binding_slot
        if [ "$probe" = delta ]; then program=$tmp/codec.apace; entry=pd_encode; fi
        if [ "$probe" = key-parts ]; then entry=fs_key_length; fi
        if [ "$probe" = base-cache ]; then entry=mb_packed; fi
        if [ "$probe" = pack-index ]; then entry=px_find; fi
        if [ "$probe" = pack-versions ]; then entry=inc_ordered; fi
        if [ "$probe" = fingerprint ]; then entry=inc_digest; fi
        if [ "$probe" = index-limit ]; then entry=inc_prepare; fi
        if [ "$probe" = index-pages ]; then entry=ri_path; fi
        if [ "$probe" = path-order ]; then entry=fs_indexes; fi
        "$author" focus "$program" "$entry" > "$tmp/slot"
        {
            printf '(change %s\n' "$(awk 'NR == 1 {print $2}' "$tmp/slot")"
            cat "tests/$probe.edit"
            printf ')\n'
        } | "$author" change "$program" > "$tmp/$probe.apace"
        "$tools/apace-process" --canonical "$tmp/$probe.apace" "$tmp/$probe"
        if [ "$probe" = fingerprint ]; then
            # Start past the first byte and force reads of at most 3,071
            # bytes. Test the SHA padding boundary and exact chunk lengths.
            for n in 0 1 55 56 63 64 65 8191 8192 8193 8247 8248 16384 16447; do
                dd if="$program" of="$tmp/chunk" bs=1 count="$n" 2>/dev/null
                expected=$(reference "$tmp/chunk")
                "$tmp/$probe" < "$tmp/chunk" > "$tmp/seen"
                test "$(od -An -v -tx1 "$tmp/seen" | tr -d '[:space:]')" = "${expected#*h}01"
            done
            printf 'pipe' | "$tmp/$probe" > "$tmp/seen"
            dd if=/dev/zero bs=33 count=1 2>/dev/null | cmp - "$tmp/seen"
            echo 'Pack fingerprints, short reads and non-regular inputs passed.'
        elif [ "$probe" = index-pages ]; then
            # The writer appends checksum levels to the same file it reads.
            # Exercise every depth and both sides of a full checksum page.
            for shape in 4096:4096 4608:64 524288:4096 524800:64 67109376:64; do
                n=${shape%:*}
                file=$tmp/pages
                printf z | dd of="$file" bs=1 seek="$((n-1))" 2>/dev/null
                "$tmp/$probe" < "$file" >> "$file" 2> "$tmp/name"
                tail -c "${shape#*:}" "$file" > "$tmp/root"
                expected=$(reference "$tmp/root")
                test "$(cat "$tmp/name")" = "0 h${expected#*h}"
            done
            echo 'Private index checksum roots, page boundaries and changed digests passed.'
        elif [ "$probe" = pack-index ]; then
            # Synthetic search rows. The last two keys have the same first
            # three bytes. Looking up the first key caches the middle row.
            mkdir -p "$tmp/index/objects"
            {
                printf 'ACCORDIX\001\000\000\000\003\000\000\000'
                printf '%056d' 0 | tr 0 '\000'
                printf '\377\377\377a'
                printf '%052d' 0 | tr 0 '\000'
                # A matching delta row has nonzero fields after its key.
                printf '\377\377\377b'
                printf '%028d' 0 | tr 0 '\000'
                printf '\001\000\001\000\002\200\000\000\002\000\000\000'
                printf '\001\000\000\000\001\002\003\000\000\000\000\000'
            } > "$tmp/index/objects/.pack-index"
            : > "$tmp/index/objects/.pack-data"
            end=$(printf '%056d' 0)
            "$tmp/$probe" "$tmp/index" "0 h00000000$end" "0 hffffff61$end" \
                "65537 hffffff62$end" "0 hffffff63$end"
            echo 'Packed index prefix matches, misses and release passed.'
        elif [ "$probe" = path-order ]; then
            # Check selection independently of directory lookups. A file and a
            # descendant cannot both exist on disk, even if ordering is broken.
            "$tmp/$probe" snapshot store root --file a00 --file a/b --file a. --file a-
            for conflict in a a/b; do
                rc=0
                "$tmp/$probe" snapshot store root --file a --file a- --file a. --file "$conflict" || rc=$?
                test "$rc" = 1
            done
            # Split only the generated option/name pairs.
            set -- $(awk 'BEGIN { for (i = 1023; i >= 0; --i) printf "--file sub/name%04d ", i }')
            "$tmp/$probe" snapshot store root "$@"
            echo '1,024 reversed paths, duplicate names and separated descendants passed.'
        else
            "$tmp/$probe"
        fi
    done
    echo 'All 16,777,217 file sizes and 256 character encodings passed.'
    echo "Loose and packed replay index limits and dependency overflow passed."
    echo 'Base cache boundaries, collisions and descriptor isolation passed.'
    echo 'Bounded copy and insert deltas and malformed stream checks passed.'
    echo '1,048,577 lifetime IDs, collisions, retirement and project reset passed.'
)
sh tests/incremental.sh "$tmp/one" "$tmp/two" tests/flip.apace
sh tests/resume.sh "$tools" "$tmp/all.apace" .build/accord tests/flip.apace
sh tests/pack-reads.sh "$tools" "$tmp/all.apace" .build/accord
sh tests/projects.sh .build/accord "$tmp/all.apace" "$tools"

# Keep the original standalone worker's batch tests. No worker executable
# is installed with the application.
mkdir "$tmp/stream"
cp "$tools/lib/author" "$tmp/stream/author"
cp "$tools/c" "$tmp/stream/compiler"
(
    export APACE_AUTHOR_BUILD="$tmp/stream"
    author=$tools/lib/apace-author
    "$author" build store.apace "$tmp/stream/store"
    "$author" build history.apace "$tmp/stream/history"
)
sh tests/decisions.sh "$tmp/stream"
# The worker borrows just the object or key, excluding the command
# header and (for verification) the key immediately before the object.
printf 'K\000abc' | "$tmp/stream/store" > "$tmp/reply"
printf '%s' "$abc" | cmp - "$tmp/reply"
printf 'L\103%s' "$abc" | "$tmp/stream/store" > "$tmp/reply"
printf '%s' "$abc" | cmp - "$tmp/reply"
printf 'V\103%sabc' "$abc" | "$tmp/stream/store" > "$tmp/reply"
printf '%s' "$abc" | cmp - "$tmp/reply"
if printf 'V\103%sabd' "$abc" | "$tmp/stream/store" > "$tmp/reply"; then exit 1; fi
test ! -s "$tmp/reply"
# Exercise the Apace batch reader directly at its row limit.
empty_key=$(./accord key </dev/null)
printf '\000\000\000\000\103%s' "$empty_key" > "$tmp/row"
cp "$tmp/row" "$tmp/rows"
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    cat "$tmp/rows" "$tmp/rows" > "$tmp/double"
    mv "$tmp/double" "$tmp/rows"
done
{ printf 'B\000'; cat "$tmp/rows"; } > "$tmp/request"
"$tmp/stream/store" < "$tmp/request" > "$tmp/reply"
printf '\001' | cmp - "$tmp/reply"
cat "$tmp/row" >> "$tmp/request"
if "$tmp/stream/store" < "$tmp/request" > "$tmp/reply"; then exit 1; fi
test ! -s "$tmp/reply"
for invalid in 'B\000' 'B\000\377\377\377\377\103' 'B\000\000\000\000\001\103'; do
    if printf '%b' "$invalid" | "$tmp/stream/store" > "$tmp/reply"; then exit 1; fi
    test ! -s "$tmp/reply"
done
printf 'Batch verification framing and limits passed.\n'

# Selecting a directory inside objects must fail even several levels down.
mkdir "$tmp/project"
key=$(./accord snapshot "$db" "$tmp/project")
within=$db/objects/nested/deeper
mkdir -p "$within"
reject snapshot "$db" "$within"
reject checkout "$db" "$key" "$within/checkout"
test ! -e "$within/checkout"

# Exercise the large-file path even in the short suite.
dd if=/dev/zero of="$tmp/project/file" bs=1048576 count=2 2>/dev/null
key=$(./accord snapshot "$db" "$tmp/project" --file file)
./accord checkout "$db" "$key" "$tmp/complete"
cmp "$tmp/project/file" "$tmp/complete/file"
printf x | dd of="$tmp/project/file" bs=1 seek=16777216 conv=notrunc 2>/dev/null
reject snapshot "$db" "$tmp/project" --file file
test "$(./accord verify-snapshot "$db" "$key")" = "$key"
echo 'Accord tests passed.'
