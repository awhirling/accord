#!/bin/sh
set -eu
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/accord-diff.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
db="$tmp/store"
root="$tmp/tree"
mkdir "$db" "$root"
save() { ./accord snapshot "$db" "$root" "$@"; }
report() { ./accord diff "$db" "$1" "$2" --json; }
expect() {
    ./accord diff "$db" "$1" "$2" > "$tmp/out"
    cmp "$tmp/out" -
}
reject() {
    if ./accord diff "$db" "$@" > "$tmp/out" 2> "$tmp/error"; then
        echo "Unexpected comparison success for $*" >&2
        exit 1
    fi
    test ! -s "$tmp/out"
    test -s "$tmp/error"
}

empty=$(save)
cp tests/flip.apace "$root/code"
base=$(save --source code)
helper=@501851028d2e3ee2d23b7e5d3caa310f
record=@67eedefd02e483f9819a7e5c7b0df020
main=@d41b759a39e9ef6b8e60ab7e0eefcf9e
expect "$empty" "$base" <<END
+ fn invert $helper
+ type cell $record
+ fn main $main
+ source "code"
END
expect "$base" "$empty" <<END
- fn invert $helper
- type cell $record
- fn main $main
- source "code"
END
test "$(report "$base" "$base")" = \
    "{\"before\":\"$base\",\"after\":\"$base\",\"definitions\":[],\"files\":[]}"
reject "$base" "$empty" --other
reject "$empty"
reject "$empty" 'no such key'

# A label edit keeps its ID. Multiple changed parts stay in grammar order.
sed -e 's/label invert/label flip/' -e 's/(export)/(export flip)/' \
    -e 's/(out u8)/(out u32)/' -e 's/(body (bnot (field entry value)))/(body (field entry value))/' \
    -e 's/label cell/label row/' -e 's/(value u8)/(value u32)/' tests/flip.apace > "$root/code"
edit=$(save --source code)
expect "$base" "$edit" <<END
~ fn invert.label -> flip $helper
~ fn flip.export $helper
~ fn flip.contract $helper
~ fn flip.body $helper
~ type cell.label -> row $record
~ type row.shape $record
~ source "code" bytes
END
report "$base" "$edit" > "$tmp/json"
report "$base" "$edit" > "$tmp/repeat"
cmp "$tmp/json" "$tmp/repeat"
grep -Fq "\"id\":\"$helper\",\"kind\":\"fn\"" "$tmp/json"
grep -Fq '"shape":{"before":' "$tmp/json"
grep -Fq '"changes":["bytes"]' "$tmp/json"

# Changing a formatted part's width must not hide a separate whitespace
# edit in another part, including one that follows the replacement.
sed '1s/$/ /' tests/flip.apace > "$root/code"
formatted=$(save --source code)
sed 's/(body (bnot (field entry value)))/(body (field entry value))/' "$root/code" > "$tmp/replaced"
cp "$tmp/replaced" "$root/code"
replacement=$(save --source code)
expect "$formatted" "$replacement" <<END
~ fn invert.body $helper
~ source "code" bytes
END
sed 's/label cell/label  cell/' "$tmp/replaced" > "$root/code"
both=$(save --source code)
expect "$formatted" "$both" <<END
~ fn invert.body $helper
~ source "code" layout bytes
END
expect "$both" "$replacement" <<'END'
~ source "code" layout bytes
END

# Only the replacement span is formatted. The storage layout changes,
# while every byte outside the body survives.
sed 's/(body (bnot (field entry value)))/(body   (field entry value))/' tests/flip.apace > "$root/code"
inside=$(save --source code)
expect "$base" "$inside" <<END
~ fn invert.body $helper
~ source "code" bytes
END
report "$inside" "$base" > "$tmp/json"
grep -Fq '"layout":"verbatim"' "$tmp/json"
grep -Fq '"layout":"canonical"' "$tmp/json"
grep -Fq '"changes":["bytes"]' "$tmp/json"

# Reorder and redistribute unchanged definitions. The membership arrays
# retain declaration order, including when only one member remains.
{ sed -n '1p;3p' tests/flip.apace; sed -n '2p;4p' tests/flip.apace; } > "$root/code"
reordered=$(save --source code)
expect "$base" "$reordered" <<'END'
~ source "code" members bytes
END
sed -n '1p;2p;4p' tests/flip.apace > "$root/code"
sed -n '1p;3p' tests/flip.apace > "$root/types"
split=$(save --source types --source code)
expect "$reordered" "$split" <<'END'
~ source "code" members bytes
+ source "types"
END
report "$reordered" "$split" > "$tmp/json"
grep -Fq '"definitions":[]' "$tmp/json"
grep -Fq "\"members\":[\"$record\",\"$helper\",\"$main\"]" "$tmp/json"
grep -Fq "\"members\":[\"$helper\",\"$main\"]" "$tmp/json"
grep -Fq "\"members\":[\"$record\"]" "$tmp/json"

# Same ID across snapshots with incompatible kinds. Even a successful
# merge prefix must not reach stdout.
sed -n '1p;3p' tests/flip.apace | sed "s/$record/$main/" > "$root/code"
kind=$(save --source code)
reject "$base" "$kind" --json
grep -q 'different kinds' "$tmp/error"

# Same bytes under a different role or mode. An ordinary file move
# appears as two paths, with no inferred relationship.
printf '(apace 0)\n' > "$root/a"
plain=$(save --file a)
source=$(save --source a)
expect "$plain" "$source" <<'END'
~ source "a" role file -> source
END
chmod 700 "$root/a"
executable=$(save --file a)
expect "$plain" "$executable" <<'END'
~ file "a" mode plain -> executable
END
expect "$source" "$executable" <<'END'
~ file "a" role source -> file mode plain -> executable
END
odd=$(printf 'café"\nend')
mv "$root/a" "$root/$odd"
moved=$(save --file "$odd")
expect "$executable" "$moved" <<'END'
- file "a" executable
+ file "café\"\u000aend" executable
END
report "$executable" "$moved" > "$tmp/json"
grep -Fq '"path":"café\"\u000aend","before":null,"after":{"role":"file","mode":"executable"' "$tmp/json"

# No working tree or writable store is needed. Computing materialized
# source keys must not leave new objects behind.
rm -r "$root"
find "$db/objects" -type f | sort > "$tmp/original"
chmod 500 "$db/objects"
report "$base" "$edit" > "$tmp/offline"
cmp "$tmp/repeat" "$tmp/offline"
chmod 700 "$db/objects"
find "$db/objects" -type f | sort > "$tmp/current"
cmp "$tmp/original" "$tmp/current"

# Verify even shared and identical objects before reporting any changes.
asset=$(printf '(apace 0)\n' | ./accord key)
chmod 600 "$db/objects/$asset"
printf '(apace 1)\n' > "$db/objects/$asset"
reject "$plain" "$executable"
reject "$plain" "$plain" --json
rm "$db/objects/$asset"
reject "$base" "$plain" --json
reject "$plain" "$base"
printf 'Definition, layout, membership, role, mode and offline comparison cases passed.\n'
