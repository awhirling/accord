#!/bin/sh
# Byte literals share canonical graph parts with ordinary array expressions.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-bytes.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db=$tmp/store
root=$tmp/source
mkdir "$db" "$root"
first=@10000000000000000000000000000001
second=@10000000000000000000000000000002
source_file() {
    printf '(apace 0)\n'
    printf '(fn %s (label text) (export) (contract (in) (out (array u8 12)) (require true) (ensure true)) (body %s))\n' "$first" "$1"
    printf '(fn %s (label tail) (export) (contract (in) (out (array u8 4)) (require true) (ensure true)) (body %s))\n' "$second" "$2"
}
save() { ./accord snapshot "$db" "$root" --source code; }
reject() {
    if ./accord "$@" > "$tmp/unexpected" 2> "$tmp/error"; then
        echo "Unexpected success for $1" >&2
        exit 1
    fi
    test ! -s "$tmp/unexpected"
    test -s "$tmp/error"
}
expect() {
    ./accord diff "$db" "$1" "$2" > "$tmp/report"
    cmp "$tmp/report" -
}

# Unbalanced parentheses inside a literal must never end the enclosing part.
text='(bytes 12 "))\"\\ \x00\r\n\t(")'
other='(bytes 12 "((\"\\ \x00\r\n\t)")'
tail='(bytes 4 "q")'
source_file "$text" "$tail" > "$root/code"
base=$(save)
test "$(./accord verify-snapshot "$db" "$base")" = "$base"
./accord checkout "$db" "$base" "$tmp/recovered"
cmp "$root/code" "$tmp/recovered/code"
test "$(./accord snapshot "$db" "$tmp/recovered" --source code)" = "$base"
source_file '(put (put (put (put (put (put (put (put (put (fill u8 12 0) 0 41) 1 41) 2 34) 3 92) 4 32) 6 13) 7 10) 8 9) 9 40)' \
    '(put (fill u8 4 0) 0 113)' > "$tmp/expanded"
./accord program "$db" "$base" > "$tmp/program"
cmp "$tmp/expanded" "$tmp/program"
cp "$tmp/program" "$root/code"
expanded=$(save)
expect "$base" "$expanded" <<'END'
~ source "code" layout verbatim -> canonical bytes
END
./accord diff "$db" "$base" "$expanded" --json > "$tmp/json"
grep -Fq '"definitions":[]' "$tmp/json"
grep -Fq '"changes":["layout","bytes"]' "$tmp/json"

source_file "$other" "$tail" > "$root/code"
edit=$(save)
expect "$base" "$edit" <<END
~ fn text.body $first
~ source "code" bytes
END
source_file "$text" '(bytes 4 "r")' > "$root/code"
later=$(save)
expect "$base" "$later" <<END
~ fn tail.body $second
~ source "code" bytes
END
source_file "$other" '(bytes  4 "\x71")' > "$root/code"
both=$(save)
expect "$base" "$both" <<END
~ fn text.body $first
~ source "code" layout bytes
END

# A valid verbatim object from the other snapshot cannot replace this layout.
layout=$(./accord key "$tmp/recovered/code")
changed=$(./accord key "$root/code")
./accord get "$db" "$base" > "$tmp/root"
map=$(sed 's/^.*(files //;s/))$//' "$tmp/root")
./accord get "$db" "$map" > "$tmp/map"
replacement=$(sed "s/$layout/$changed/" "$tmp/map" | ./accord put "$db")
bad=$(sed "s/$map/$replacement/" "$tmp/root" | ./accord put "$db")
reject verify-snapshot "$db" "$bad"
reject program "$db" "$bad"
reject checkout "$db" "$bad" "$tmp/failed"
test ! -e "$tmp/failed"

# Split the definitions across source files. Saving them together must
# preserve the source boundary, including whitespace around the literal.
sed -n '1p;2p' "$tmp/recovered/code" > "$root/code"
sed -n '1p;3p' "$tmp/recovered/code" > "$root/extra"
split=$(./accord snapshot "$db" "$root" --source extra --source code)
./accord program "$db" "$split" > "$tmp/program"
cmp "$tmp/expanded" "$tmp/program"
./accord checkout "$db" "$split" "$tmp/split"
cmp "$root/code" "$tmp/split/code"
cmp "$root/extra" "$tmp/split/extra"

# Reach 1 MiB after expansion, including the single source separator.
cp "$tmp/recovered/code" "$root/code"
size=$(wc -c < "$tmp/expanded")
dd if=/dev/zero bs=$((1048575 - size)) count=1 2>/dev/null | tr '\000' ' ' >> "$root/code"
limit=$(save)
./accord program "$db" "$limit" > "$tmp/program"
cmp "$tmp/expanded" "$tmp/program"
printf ' ' >> "$root/code"
reject snapshot "$db" "$root" --source code

for expr in '(bytes 1 "ab")' '(bytes 2 "\z")' '(bytes 1 "\x4")' '(bytes 2 "a" "b")' \
    '(bytes 12 "unclosed)' '(bytes 01 "q")' '"stray"'; do
    source_file "$expr" "$tail" > "$root/code"
    reject snapshot "$db" "$root" --source code
done
echo 'Quoted byte arrays, verbatim recovery and layout comparison passed.'
