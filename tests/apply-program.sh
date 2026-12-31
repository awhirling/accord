#!/bin/sh
# Apply canonical parts while keeping path ownership and unrelated text.
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-apply.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
db=$work/db
tree=$work/tree
mkdir -p "$db" "$tree/src"
snapshot() {
    ./accord snapshot "$db" "$tree" --file asset --source src/z --source src/a --source header
}
reject() {
    if ./accord apply-program "$db" "$original" "$1" > "$work/out" 2> "$work/err"; then
        echo "Unexpected success applying $1" >&2
        exit 1
    fi
    test ! -s "$work/out"
    test -s "$work/err"
}
# The original is deliberately out of order. A quoted literal contains
# parentheses, a quote, an ID marker and a backslash.
cat > "$tree/src/z" <<'SRC'
(apace 0)

(type @77777777777777777777777777777777
    (label cell)   (shape (record (n u8))))
(fn @33333333333333333333333333333333
  (label text) (export)
  (contract (in) (out (array u8 32)) (require true) (ensure true))
  (body (bytes 32 "x)@(\"z(\\y")))
SRC
cat > "$tree/src/a" <<'SRC'
(apace 0)
(fn @88888888888888888888888888888888 (label high)
 (export)    (contract (in) (out u8) (require true) (ensure true))
 (body  (let x 5 x)))
SRC
printf '(apace 0)\r\n' > "$tree/header"
printf '\000\377' > "$tree/asset"
chmod 700 "$tree/asset"
original=$(snapshot)
./accord program "$db" "$original" > "$work/base"
test "$original" = "$(./accord apply-program "$db" "$original" "$work/base")"
sed 's/(label text)/(label name)/;s/(n u8)/(n u32)/' "$tree/src/z" > "$work/changed"
mv "$work/changed" "$tree/src/z"
sed 's/(export)/(export item)/;s/(body  (let x 5 x))/(body 42)/' "$tree/src/a" > "$work/changed"
mv "$work/changed" "$tree/src/a"
expected=$(snapshot)
test "$original" != "$expected"
./accord program "$db" "$expected" > "$work/desired"
test "$expected" = "$(./accord apply-program "$db" "$original" - < "$work/desired")"
./accord checkout "$db" "$expected" "$work/after"
diff -r "$tree" "$work/after"
test -x "$work/after/asset"
./accord compact "$db" "$work/packed"
test "$expected" = "$(./accord apply-program "$work/packed" "$original" < "$work/desired")"
# Drop, rename, reorder or change a definition's kind. No implicit
# decisions about identity or placement should be made.
sed '2d' "$work/base" > "$work/fewer"
reject "$work/fewer"
sed 's/77777777777777777777777777777777/55555555555555555555555555555555/' "$work/base" > "$work/other"
reject "$work/other"
sed '2{h;d;};3G' "$work/base" > "$work/reordered"
reject "$work/reordered"
sed '3c\
(fn @77777777777777777777777777777777 (label cell) (export) (contract (in) (out u8) (require true) (ensure true)) (body 0))
' "$work/base" > "$work/kind"
reject "$work/kind"
{ cat "$work/base"; printf '\n'; } > "$work/noncanonical"
reject "$work/noncanonical"
{ cat "$work/base"; printf '\000\n'; } > "$work/zero"
reject "$work/zero"
reject "$work/missing"
./accord verify-store "$db" > "$work/verified"
echo 'Program edits across source files kept original layout, literals, modes and attachments.'
