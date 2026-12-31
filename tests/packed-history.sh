#!/bin/sh
# Check a verified prefix after compaction. With a second executable, time
# the two readers on the same bytes without asserting a particular speed.
set -eu
umask 077
export LC_ALL=C
usage() { echo "Usage: $0 NATIVE_ACCORD [SECOND_NATIVE_ACCORD]" >&2; exit 2; }
[ "$#" = 1 ] || [ "$#" = 2 ] || usage
for exe do [ -x "$exe" ] || usage; done
# Some minimal Linux images supply time only as a Bash keyword.
if [ "$#" = 2 ] && ! command -v time >/dev/null; then exec bash "$0" "$@"; fi
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
if [ "$#" = 2 ]; then
    case $2 in /*) other=$2 ;; *) other=$PWD/$2 ;; esac
    set -- "$ac" "$other"
else
    set -- "$ac"
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-pack-history.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
mkdir tree db
project=$("$ac" id)
author=$("$ac" id)
catalog=objects/.checkpoints-$project/catalog
empty=$("$ac" snapshot db tree)
save() {
    "$ac" checkpoint "$1" "$project" "$2" --parent "$3" --author "$author" --event "$(printf '@%032d' "$4")"
}
save db "$empty" none 1 > first
root=$(tail -1 "db/$catalog")
save db "$empty" "$root" 2 > second

# Fill one page from a real receipt without replaying 2,048 prefixes.
tail -n +2 "db/$catalog" > rows
"$ac" get db "$(tail -1 rows)" > template
awk '{
    for (i=3; i<=2048; i++) {
        file=sprintf("row-%04d",i)
        row=$0
        if (!sub(/event @[a-f0-9]+/,sprintf("event @%032d",i),row)) exit 1
        print row >file
        close(file)
    }
}' template
if command -v sha256sum >/dev/null; then sha256sum row-* > hashes
else shasum -a 256 row-* > hashes; fi
awk '{
    if ((getline line < $2)!=1) exit 1
    key=length(line)+1 " h" $1
    file="db/objects/" key
    print line >file
    close(file)
    print key
}' hashes >> rows
find db/objects -type f -name '[0-9]*' -exec chmod 400 {} +
{ "$ac" key rows; cat rows; } > page
sealed=$("$ac" key page)
chmod 400 page
mv -f page "db/$catalog"
printf 'new\n' > tree/file
snap=$("$ac" snapshot db tree --file file)
save db "$snap" "$root" 2049 > tail
head=$(tail -1 "db/$catalog")
test "$(sed -n '3p' "db/$catalog")" = "$sealed"
"$ac" log db "$project" > expected-log
test "$(wc -l < expected-log)" -eq 2
printf '%s\n' "$head" > expected-head
"$ac" compact db packed

report() {
    printf '{"head":"%s","events":%d,"revisions":2,"reused":%d,"replayed":%d}\n' \
        "$head" "$1" "$2" "$(($1-$2))"
}
reject() {
    if "$ac" "$@" > out 2> err; then echo "Unexpected success for $*" >&2; exit 1; fi
    test ! -s out
    test -s err
}
blocked() {
    reject verify-history packed "$project"
    reject head packed "$project"
    reject log packed "$project" --limit 1
    reject verify-history packed "$project" --full
}
# Find the sealed page's data offset in the little-endian index. It is
# the sole large entry. Also damage a row beyond the first 64 KiB.
offset=$(od -An -v -tu4 -j 16 packed/objects/.pack-index | awk -v size="${sealed%% *}" '
    {for (i=1;i<=NF;i++) {
        if (k%14==8) page=($i==size)
        if (k%14==12 && page) {print $i; n++}
        k++
    }}
    END {if (n!=1) exit 1}')
damage() {
    file=packed/objects/.pack-$1
    cp -p "$file" intact
    chmod 600 "$file"
    printf '\377' | dd of="$file" bs=1 seek="$2" conv=notrunc 2>/dev/null
    chmod 400 "$file"
    touch -r intact "$file"
    blocked
    mv -f intact "$file"
    "$ac" verify-history packed "$project" > out
    cmp warm out
}
report 2049 0 > full
report 2049 2049 > warm
for ac do
    "$ac" verify-history packed "$project" --full > out
    cmp full out
    "$ac" verify-history packed "$project" > out
    cmp warm out
done
if [ "$#" = 2 ]; then
    for trial in 1 2 3; do
        for ac do
            printf '\n%s trial %s (verify-history, head, log)\n' "$ac" "$trial" >&2
            time -p "$ac" verify-history packed "$project" > out
            cmp warm out
            time -p "$ac" head packed "$project" > out
            cmp expected-head out
            time -p "$ac" log packed "$project" > out
            cmp expected-log out
        done
        set -- "$2" "$1"
    done
fi
for ac do
    "$ac" head packed "$project" > out
    cmp expected-head out
    "$ac" log packed "$project" > out
    cmp expected-log out
    damage data "$((offset+65536))"
    damage index "$((16+56*1900+35))"
    printf damaged > "packed/objects/$sealed"
    blocked
    rm "packed/objects/$sealed"

    # Prime exactly at the page boundary. The next catalog links to the
    # whole previous page. The original marker should cover 2,048 rows.
    cp -R packed rolled
    "$ac" get rolled "$sealed" > previous
    chmod 400 previous
    mv -f previous "rolled/$catalog"
    "$ac" verify-history rolled "$project" --full > out
    printf '{"head":"%s","events":2048,"revisions":1,"reused":0,"replayed":2048}\n' "$root" | cmp - out
    cp "packed/$catalog" next
    mv -f next "rolled/$catalog"
    "$ac" verify-history rolled "$project" > out
    report 2049 2048 | cmp - out
    "$ac" log rolled "$project" > out
    cmp expected-log out
    rm -rf rolled

    # The new receipt changes the catalog while preserving the head.
    cp -R packed mixed
    "$ac" verify-history mixed "$project" --full > out
    cmp full out
    "$ac" verify-history mixed "$project" > out
    cmp warm out
    save mixed "$snap" "$head" 2050 > saved
    save mixed "$snap" "$head" 2050 > retry
    cmp saved retry
    "$ac" receipt mixed "$project" "$(printf '@%032d' 2050)" > out
    cmp saved out
    reject checkpoint mixed "$project" "$empty" --parent "$head" --author "$author" --event "$(printf '@%032d' 2050)"
    "$ac" verify-history mixed "$project" > out
    report 2050 2050 | cmp - out
    "$ac" verify-history mixed "$project" --full > out
    report 2050 0 | cmp - out
    "$ac" log mixed "$project" > out
    cmp expected-log out
    rm "mixed/objects/$(tail -1 "mixed/$catalog")"
    reject verify-history mixed "$project"
    reject head mixed "$project"
    rm -rf mixed
done
echo 'Packed history, old page damage, loose shadow and unchanged retry passed.'
