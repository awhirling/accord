#!/bin/sh
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-tree.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/objects here"
root="$tmp/source"
dest="$tmp/restored"
mkdir -p "$db" "$root/code"

reject() {
    if ./accord "$@" > "$tmp/out" 2> "$tmp/error"; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/out"
    test -s "$tmp/error"
}
put() { printf '%s\n' "$1" | ./accord put "$db"; }
bad_tree() {
    reject files "$db" "$1"
    reject checkout "$db" "$1" "$tmp/failed"
    test ! -e "$tmp/failed"
}

# A type and two functions are deliberately out of ID order across files.
# The caller uses the helper and record before either appears in path order.
sed -n '1p;4p' tests/flip.apace > "$root/code/caller"
sed -n '1p;3p;2p' tests/flip.apace > "$root/helper.apace"
printf '\000\377\r\n' > "$root/some bytes"
printf 'executable\n' > "$root/code/run"
chmod 700 "$root/code/run"
cp tests/flip.apace "$root/data.apace"
printf 'unselected' > "$root/local"
snapshot=$(./accord snapshot "$db" "$root" --file 'some bytes' --source helper.apace \
    --file data.apace --source code/caller --file code/run)
test "$(./accord verify-snapshot "$db" "$snapshot")" = "$snapshot"
./accord files "$db" "$snapshot" > "$tmp/list"
cat > "$tmp/expected" <<'END'
[{"path":"code/caller","role":"source","executable":false},{"path":"code/run","role":"file","executable":true},{"path":"data.apace","role":"file","executable":false},{"path":"helper.apace","role":"source","executable":false},{"path":"some bytes","role":"file","executable":false}]
END
cmp "$tmp/expected" "$tmp/list"
reject files "$db"
reject files "$db" invalid
reject files "$db" "$snapshot" extra
if ./accord files "$db" "$snapshot" >&- 2> "$tmp/error"; then exit 1; fi
./accord program "$db" "$snapshot" > "$tmp/program"
cmp tests/flip.apace "$tmp/program"
./accord checkout "$db" "$snapshot" "$dest"
test ! -e "$dest/local"
for name in 'some bytes' helper.apace code/caller code/run data.apace; do
    ./accord read "$db" "$snapshot" "$name" > "$tmp/file"
    cmp "$tmp/file" "$root/$name"
done
for name in '' local code Code/run ./code/run ../code/run code//run; do
    reject read "$db" "$snapshot" "$name"
    grep -Fq 'No such file' "$tmp/error"
done
test -x "$dest/code/run"
test ! -x "$dest/some bytes"
cmp "$root/helper.apace" "$dest/helper.apace"
cmp "$root/code/caller" "$dest/code/caller"
cmp "$root/some bytes" "$dest/some bytes"
cmp "$root/data.apace" "$dest/data.apace"
test "$(./accord snapshot "$db" "$dest" --source code/caller --file code/run \
    --file data.apace --source helper.apace --file 'some bytes')" = "$snapshot"

# No merging into an existing destination, even if it is empty or a link.
reject checkout "$db" "$snapshot" "$dest"
mkdir "$tmp/not-new"
reject checkout "$db" "$snapshot" "$tmp/not-new"
ln -s "$tmp/not-new" "$tmp/alias"
reject checkout "$db" "$snapshot" "$tmp/alias"
test -z "$(ls -A "$tmp/not-new")"
reject checkout "$db" "$snapshot" "$db/objects/export"
reject snapshot "$db" "$db" --file "objects/$snapshot"

# Explicit selection, regular files, exact spellings and disjoint paths.
ln -s code "$root/alias"
ln -s code/run "$root/link"
mkfifo "$root/pipe"
for path in '' . .. ./local ../local 'code/../local' '/tmp/a' 'code//' 'C:local' 'a\b' \
    code/ code link alias/run pipe missing; do
    reject snapshot "$db" "$root" --file "$path"
done
reject snapshot "$db" "$root" --source code/run
reject snapshot "$db" "$root" --file local --file local
reject snapshot "$db" "$root" --file code --file code/run
reject snapshot "$db" "$root" --source code/caller --file code/caller
reject snapshot "$db" "$root" --source code/caller
reject snapshot "$db" "$root" --source data.apace --source helper.apace
for bad in '(apace 1)' '(apace 0) (apace 0)' '(apace 0) (bad)' '(apace 0) ('; do
    printf '%s' "$bad" > "$root/bad"
    reject snapshot "$db" "$root" --source bad
done
printf '(apace 0)\000(apace 0)' > "$root/bad"
reject snapshot "$db" "$root" --source bad
sed 's/(body (bnot (field entry value)))/(body ())/' tests/flip.apace > "$root/bad"
reject snapshot "$db" "$root" --source bad
sed 's/(call invert /(call absent /' tests/flip.apace > "$root/bad"
reject snapshot "$db" "$root" --source bad
sed 's/(body (bnot/(body (use unused @00000000000000000000000000000000) (bnot/' tests/flip.apace > "$root/bad"
reject snapshot "$db" "$root" --source bad

# Report one reason on stderr. Resolve the path in source order, even when
# ordinary files or earlier source files come first in the saved file map.
diagnose() {
    expected=$1
    shift
    reject snapshot "$db" "$root" "$@"
    test "$(wc -l < "$tmp/error")" -eq 1
    grep -Fq "$expected" "$tmp/error"
}
tail -n +2 "$root/code/caller" > "$root/without header"
printf '(apace 0)\n' > "$root/first"
diagnose '"without header": Start each managed source file with (apace 0).' \
    --source 'without header' --file local --source first --source helper.apace
diagnose '"not here": Could not open' --file 'not here' --file local
diagnose 'Select each path only once' --file local --file local
diagnose 'relative path' --file ../local
diagnose 'matching definition' --source code/caller
diagnose 'same ID' --source data.apace --source helper.apace
: > "$root/bad"
diagnose '"bad": Start each managed' --source bad
printf '(apace 0) (' > "$root/bad"
diagnose '"bad": Check the spelling' --source bad
printf '(apace 0) (fn broken)' > "$root/bad"
diagnose '"bad": Check the function' --source bad
printf '(apace 0) "broken"' > "$root/bad"
diagnose 'quoted byte arrays' --source bad
printf '(apace 0)\000' > "$root/bad"
diagnose 'zero bytes' --source bad
# A file name cannot inject an extra diagnostic.
multiline='misleading
text'
printf 'bad' > "$root/$multiline"
diagnose 'Check the spelling' --source "$multiline"
if grep -q misleading "$tmp/error"; then exit 1; fi
reject replace "$db" "$snapshot" code/caller "$root/without header"
grep -Fq '"code/caller": Start each managed source file' "$tmp/error"
test "$(./accord verify-snapshot "$db" "$snapshot")" = "$snapshot"

# Empty selection, empty sources, UTF-8 names and arbitrary ordinary data.
empty=$(./accord snapshot "$db" "$root")
test "$(./accord files "$db" "$empty")" = '[]'
./accord checkout "$db" "$empty" "$tmp/no-files"
test -z "$(ls -A "$tmp/no-files")"
printf '(apace 0)\n' > "$root/header"
: > "$root/café"
plain=$(./accord snapshot "$db" "$root" --file café --source header)
./accord checkout "$db" "$plain" "$tmp/plain"
cmp "$tmp/plain/header" "$root/header"
test -f "$tmp/plain/café" && test ! -s "$tmp/plain/café"
./accord read "$db" "$plain" café > "$tmp/file"
test ! -s "$tmp/file"
odd=$(printf 'café"\n\t\177end')
: > "$root/$odd"
escaped=$(./accord snapshot "$db" "$root" --file "$odd")
test "$(./accord files "$db" "$escaped")" = '[{"path":"café\"\u000a\u0009\u007fend","role":"file","executable":false}]'
./accord compact "$db" "$tmp/packed" > /dev/null
./accord files "$tmp/packed" "$snapshot" > "$tmp/list"
cmp "$tmp/expected" "$tmp/list"

# Exercise the short-entry limit on both sides and carry the file count
# through 255. A one-byte object's key is 67 bytes, leaving 103 for its path.
many="$tmp/many"
mkdir "$many"
cp "$root/header" "$many/code"
set -- --source code
for n in 102 103 104; do
    name=$(printf '%0*d' "$n" "$n")
    printf x > "$many/$name"
    chmod 700 "$many/$name"
    set -- "$@" --file "$name"
done
i=0
while [ "$i" -lt 256 ]; do
    printf '%s' "$i" > "$many/part-$i"
    set -- "$@" --file "part-$i"
    i=$((i + 1))
done
mixed=$(./accord snapshot "$db" "$many" "$@")
./accord checkout "$db" "$mixed" "$tmp/all"
diff -r "$many" "$tmp/all"
for n in 102 103 104; do
    test -x "$tmp/all/$(printf '%0*d' "$n" "$n")"
done
test ! -x "$tmp/all/part-255"

# Deliberately store malformed, but correctly hashed, records.
graph=$(put '(graph 0 (apace 0))')
blob=$(put 'payload')
tree() { put "(snapshot 0 (graph $graph) (files $1))"; }
file_map() { put "(files 0 $1)"; }
# A maximum-length path can exceed the local filesystem's checkout limit.
long_path() {
    awk -v a="$1" -v slash="$2" 'BEGIN {
        for (i = 1; i <= 4095; i++) printf "%s", i % 256 ? a : slash
    }'
}
long=$(tree "$(file_map "(file p$(long_path 61 2f) plain $blob)")")
test "$(./accord files "$db" "$long")" = "[{\"path\":\"$(long_path a /)\",\"role\":\"file\",\"executable\":false}]"
bad_tree "$blob"
bad_tree "$(put "(snapshot 0 (graph $graph) (files $graph))")"
bad_tree "$(put "(snapshot 0  (graph $graph) (files $(put '(files 0)')))")"
bad_tree "$(tree "$(file_map "(source p61 (members) (verbatim $(./accord put "$db" "$root/header")))")")"
for hex in '' 0 00 2e 2e2e2f61 2f61 612f 615c62 433a61 ff c080 eda080 f4908080 2F; do
    bad_tree "$(tree "$(file_map "(file p$hex plain $blob)")")"
done
for entry in "(file p61 unknown $blob)" "(source p61 (members @00000000000000000000000000000000) canonical)" \
    "(file p61 plain $blob) (file p61 plain $blob)" "(file p62 plain $blob) (file p61 plain $blob)" \
    "(file p61 plain $blob) (file p612f62 plain $blob)"; do
    bad_tree "$(tree "$(file_map "$entry")")"
done

# These IDs exist in the graph. Require a partition across source paths,
# strict ID order and the right type of object in every definition slot.
id=@67eedefd02e483f9819a7e5c7b0df020
label=$(put '(label cell)')
shape=$(put '(shape (record (value u8)))')
def=$(put "(definition 0 type (label $label) (shape $shape))")
graph=$(put "(graph 0 (apace 0) ($id $def))")
single=$(file_map "(source p61 (members $id) canonical)")
./accord verify-snapshot "$db" "$(tree "$single")" > /dev/null
bad_tree "$(tree "$(put '(files 0)')")"
bad_tree "$(tree "$(file_map "(source p61 (members $id $id) canonical)")")"
graph=$(put "(graph 0 (apace 0) ($id $def) ($id $def))")
bad_tree "$(tree "$single")"
wrong=$(put "(definition 0 type (label $shape) (shape $label))")
graph=$(put "(graph 0 (apace 0) ($id $wrong))")
bad_tree "$(tree "$single")"

# A verified program also depends on the availability of every tracked file.
asset=$(./accord key "$root/some bytes")
chmod 600 "$db/objects/$asset"
printf 'oops' > "$db/objects/$asset"
reject program "$db" "$snapshot"
bad_tree "$snapshot"
reject read "$db" "$snapshot" code/caller
rm "$db/objects/$asset"
reject read "$db" "$snapshot" helper.apace
grep -Fq "$asset" "$tmp/error"
reject verify-snapshot "$db" "$snapshot"
grep -Fq "$asset" "$tmp/error"
bad_tree "$snapshot"

# An interrupted write in a nested private directory must not expose a
# partial checkout. The same snapshot can be read on the next attempt.
cp store.apace "$root/code/large"
large=$(./accord snapshot "$db" "$root" --file café --file code/large)
(
    trap '' XFSZ
    ulimit -f 1
    reject checkout "$db" "$large" "$tmp/failed"
    test ! -e "$tmp/failed"
    grep -q 'write:' "$tmp/error"
)
test -z "$(find "$tmp" -name '.accord-checkout-*')"
./accord checkout "$db" "$large" "$tmp/complete"
cmp store.apace "$tmp/complete/code/large"
printf 'Snapshot selection, bindings, modes, reconstruction and rejection cases passed.\n'
