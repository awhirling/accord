#!/bin/sh
# Make a long catalog without replaying every prefix on the way there.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 1 ] || [ ! -x "$1" ]; then
    echo "Usage: $0 NATIVE_ACCORD" >&2
    exit 2
fi
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-long.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
work=$(CDPATH='' cd -P "$work" && pwd)
cd "$work"
mkdir tree db
project=$("$ac" id)
author=$("$ac" id)
snap=$("$ac" snapshot db tree)
catalog=db/objects/.checkpoints-$project/catalog
"$ac" checkpoint db "$project" "$snap" --parent none --author "$author" --event "$("$ac" id)" > first
head=$("$ac" head db "$project")
submit() {
    "$ac" checkpoint db "$project" "$snap" --parent "$head" --author "$author" --event "$(printf '@%032d' "$1")"
}
submit 2 > second
tail -n +2 "$catalog" > start
template=$(tail -n 1 start)
"$ac" get db "$template" > template
# Give each unchanged receipt a different event ID. Keep their exact order.
receipts() {
    awk -v start="$1" -v end="$2" '{
        for(i=start; i<=end; i++) {
            name=sprintf("row-%04d",i)
            line=$0
            if (!sub(/event @[a-f0-9]+/,sprintf("event @%032d",i),line)) exit 1
            print line >name
            close(name)
        }
    }' template
    if command -v sha256sum >/dev/null; then
        sha256sum row-* > digests
    else
        shasum -a 256 row-* > digests
    fi
    awk '{
        if ((getline line < $2)!=1) exit 1
        close($2)
        key=length(line)+1 " h" $1
        path="db/objects/" key
        print line >path
        close(path)
        print key
    }' digests
    rm row-*
    find db/objects -type f -name '[0-9]*' -exec chmod 400 {} +
}
receipts 3 4095 > keys
test "$(wc -l < keys)" -eq 4093
install_payload() {
    { "$ac" key payload; cat payload; } > next
    chmod 400 next
    mv -f next "$catalog"
}
install_count() {
    { cat start; head -n "$(($1-2))" keys; } > payload
    install_payload
}
revisions=1
report() {
    actual=$("$ac" verify-history db "$project" ${3-})
    expected="{\"head\":\"$head\",\"events\":$1,\"revisions\":$revisions,\"reused\":$2,\"replayed\":$(($1-$2))}"
    if [ "$actual" != "$expected" ]; then
        printf 'Expected %s\nReceived %s\n' "$expected" "$actual" >&2
        exit 1
    fi
}
reject() {
    if "$@" > out 2> err; then
        echo "Unexpected success for $*" >&2
        exit 1
    fi
    test ! -s out
    test -s err
}
install_count 999
report 999 2
install_count 2047
report 2047 999
cp "$catalog" short
submit 2048 > last
report 2048 2048
report 2048 0 --full
test "$("$ac" projects db)" = \
    "[{\"project\":\"$project\",\"head\":\"$head\",\"events\":2048,\"revisions\":1}]"
cp "$catalog" good
submit 2048 > retry
cmp last retry
submit 2 > retry
cmp second retry
# Match the full event ID even when the prefix and last digit coincide.
for i in 12 102 1002 2002 2042; do
    event=$(printf '@%032d' "$i")
    "$ac" receipt db "$project" "$event" > expected
    grep -Fq "\"event\":\"$event\"" expected
    submit "$i" > retry
    cmp expected retry
done
reject "$ac" receipt db "$project" "$(printf '@%032d' 2052)"
cmp good "$catalog"
# An oversized flat catalog is invalid. Appending to a full one seals it.
install_count 2049
reject "$ac" projects db
reject "$ac" head db "$project"
reject "$ac" log db "$project"
mv -f good "$catalog"
test "$("$ac" head db "$project")" = "$head"
echo 'Flat catalogs, long cache prefixes and exact retries passed.'

check_rollover() {
    "$ac" get db "$1" > decoded
    cmp previous decoded
    printf '(checkpoints 1 %s)\n%s\n%s\n' "$project" "$1" "$2" > expected-page
    { "$ac" key expected-page; cat expected-page; } > expected-catalog
    cmp expected-catalog "$catalog"
}
cp "$catalog" previous
page1=$("$ac" key previous)
test ! -e "db/objects/$page1"
submit 2049 > boundary
check_rollover "$page1" "$(sed -n '2047p' keys)"
report 2049 2049
cp "$catalog" good

# Changing only the link must invalidate the marker. Swap the first
# two unchanged receipts, keeping both the head and tail event intact.
awk 'NR==1 {next} NR==4 {save=$0;next} NR==5 {print;print save;next} {print}' previous > payload
{ "$ac" key payload; cat payload; } > alternate
swapped=$("$ac" put db alternate)
test "$swapped" != "$page1"
sed "s/$page1/$swapped/" expected-page > payload
install_payload
report 2049 0
report 2049 2049
cp -f good "$catalog"
report 2049 0

# A valid but incomplete catalog cannot serve as a sealed page.
partial=$("$ac" put db short)
sed "s/$page1/$partial/" expected-page > payload
install_payload
reject "$ac" verify-history db "$project"
reject "$ac" log db "$project"

# A second object with a fresh key and an already reserved event ID
# must fail even when the original receipt is on a different page.
other=$("$ac" id)
duplicate=$(sed "s/$author/$other/" template | "$ac" put db)
test "$duplicate" != "$template"
{ cat expected-page; printf '%s\n' "$duplicate"; } > payload
install_payload
reject "$ac" log db "$project"
reject "$ac" verify-history db "$project" --full
mv -f good "$catalog"
report 2049 2049

# Fill most of the second page offline. Only the new suffix needs replay.
{ cat expected-page; tail -n +2048 keys; } > payload
install_payload
report 4095 2049
submit 4096 > last
report 4096 4096
cp -f "$catalog" previous
page2=$("$ac" key previous)
test ! -e "db/objects/$page2"
root=$head
empty=$snap
printf 'new file\n' > tree/file
snap=$("$ac" snapshot db tree --file file)
submit 4097 > changed
head=$(tail -n 1 "$catalog")
test "$root" != "$head"
check_rollover "$page2" "$head"
revisions=2
report 4097 4097
report 4097 0 --full

# Read the original revision and both pages of receipts from a newer head.
test "$("$ac" resolve db "$project" "$root")" = "$empty"
test "$("$ac" resolve db "$project" "$head")" = "$snap"
reject "$ac" resolve db "$project" "$template"
printf '%s\n' "$empty" "$head" "$snap" > pair-want
"$ac" resolve db "$project" "$root" --with-head > pair-got
cmp pair-want pair-got
cp "$catalog" good
for i in 2 2049 4096; do
    event=$(printf '@%032d' "$i")
    "$ac" checkpoint db "$project" "$empty" --parent "$root" --author "$author" --event "$event" > retry
    "$ac" receipt db "$project" "$event" > lookup
    cmp lookup retry
    test "$(cat retry)" = \
        "{\"event\":\"$event\",\"status\":\"unchanged\",\"revision\":\"$root\",\"snapshot\":\"$empty\",\"head\":\"$head\"}"
done
reject submit 2
grep -Fq 'different request' err
reject "$ac" receipt db "$project" "$(printf '@%032d' 4102)"
cmp good "$catalog"
edited=$head
"$ac" restore db "$project" "$root" --parent "$edited" --author "$author" --event "$("$ac" id)" > restored
head=$(tail -n 1 "$catalog")
test "$head" != "$edited"
test "$head" != "$root"
revisions=3
report 4098 4098
test "$("$ac" head db "$project")" = "$head"
test "$("$ac" projects db)" = \
    "[{\"project\":\"$project\",\"head\":\"$head\",\"events\":4098,\"revisions\":3}]"
"$ac" log db "$project" > log
test "$(wc -l < log)" -eq 3
sed -n '1p' log | grep -Fq "\"revision\":\"$head\",\"parent\":\"$edited\",\"snapshot\":\"$empty\",\"action\":\"restore\""
sed -n '1p' log | grep -Fq "\"target\":\"$root\""
sed -n '2p' log | grep -Fq "\"revision\":\"$edited\",\"parent\":\"$root\""
sed -n '3p' log | grep -Fq "\"revision\":\"$root\",\"parent\":\"none\""

# A packed copy must carry every sealed page, including off-head receipts.
"$ac" compact db packed
"$ac" verify-history packed "$project" --full > packed-full
grep -Fq '"events":4098,"revisions":3,"reused":0,"replayed":4098' packed-full
"$ac" log packed "$project" > packed-log
cmp log packed-log
# A receipt cursor can cross from the second sealed page into the first.
before=$(printf '@%032d' 2049)
prior=$(printf '@%032d' 2048)
expected="[$("$ac" receipt db "$project" "$prior")]"
test "$("$ac" receipts db "$project" --before "$before" --limit 1)" = "$expected"
test "$("$ac" receipts packed "$project" --limit 1 --before "$before")" = "$expected"
# The oldest revision follows 4,095 unchanged receipts across two pages.
sed -n '3s/^/[/p' log > oldest
"$ac" log db "$project" --limit 1 --before "$edited" > page
cmp oldest page
"$ac" log packed "$project" --before "$edited" --limit 1 > page
cmp oldest page
test "$("$ac" log packed "$project" --before "$root")" = '[]'
event=$(printf '@%032d' 2)
"$ac" receipt db "$project" "$event" > expected-receipt
"$ac" checkpoint packed "$project" "$empty" --parent "$root" --author "$author" --event "$event" > actual-receipt
cmp expected-receipt actual-receipt
"$ac" restore packed "$project" "$edited" --parent "$head" --author "$author" --event "$("$ac" id)" > packed-restore
test "$("$ac" resolve packed "$project" "$("$ac" head packed "$project")")" = "$snap"
test "$("$ac" head db "$project")" = "$head"

# Old links and their records stay mandatory even with a warm marker.
cp -f "$catalog" good
for key in "$page1" "$template"; do
    object=db/objects/$key
    cp -p "$object" backup
    chmod 600 "$object"
    printf '\377' | dd of="$object" bs=1 conv=notrunc 2>/dev/null
    chmod 400 "$object"
    touch -r backup "$object"
    reject "$ac" verify-history db "$project"
    reject "$ac" projects db
    reject "$ac" log db "$project"
    reject "$ac" log db "$project" --limit 1
    reject "$ac" receipts db "$project" --limit 1
    reject "$ac" log db "$project" --before "$root"
    reject submit 4099
    cmp good "$catalog"
    mv -f backup "$object"
    report 4098 4098
done
echo 'Two sealed pages, cross-page retries, restores and damaged ancestor checks passed.'

# Extend the original branch at event 4096 with two more sealed
# pages and a one-row tail. Grow the staging area, then expand the
# oldest page first without overwriting a newer page's keys.
receipts 4097 8193 > more
page=$page2
for span in 1,2048 2049,4096; do
    {
        printf '(checkpoints 1 %s)\n%s\n' "$project" "$page"
        sed -n "${span}p" more
    } > payload
    page=$({ "$ac" key payload; cat payload; } | "$ac" put db)
done
{ printf '(checkpoints 1 %s)\n%s\n' "$project" "$page"; tail -n 1 more; } > payload
install_payload
head=$root
snap=$empty
revisions=1
report 8193 0 --full
report 8193 8193
for i in 2 4097 8193; do
    submit "$i" > retry
    "$ac" receipt db "$project" "$(printf '@%032d' "$i")" > lookup
    cmp retry lookup
done
echo 'Four sealed pages and a one-event tail passed.'

# Revisions have their own identity-history counter. Advance it past 120
# with a live definition in every revision, then append through the CLI.
project=$("$ac" id)
catalog=db/objects/.checkpoints-$project/catalog
printf '(apace 0)\n(type @e6e35222ab534a86942d3b5b006d0262 (label cell) (shape (record (n u8))))\n' > tree/source
left=$("$ac" snapshot db tree --source source)
printf '\n' >> tree/source
right=$("$ac" snapshot db tree --source source)
test "$left" != "$right"
note=$("$ac" key </dev/null)
"$ac" checkpoint db "$project" "$left" --parent none --author "$author" --event "$("$ac" id)" > first
head=$("$ac" head db "$project")
tail -n +2 "$catalog" > payload
i=2
while [ "$i" -le 128 ]; do
    if [ "$((i%2))" = 0 ]; then snap=$right; else snap=$left; fi
    head=$(printf '(revision 0 (project %s) (event @%032d) (parent %s) (snapshot %s) (author %s) (edit) (checkpoint %s))\n' \
        "$project" "$i" "$head" "$snap" "$author" "$note" | "$ac" put db)
    printf '%s\n' "$head" >> payload
    i=$((i+1))
done
install_payload
snap=$left
submit 129 > last
"$ac" verify-history db "$project" --full > report
grep -Fq '"events":129,"revisions":129,"reused":0,"replayed":129' report
echo '129 revisions with a continuing definition passed.'

# Discovery must stop before publishing a truncated list. No catalog
# contents are needed to distinguish the discovery limit from replay.
mkdir -p crowded/objects
awk 'BEGIN {for(i=1; i<=1025; i++) printf "crowded/objects/.checkpoints-@%032d\n",i}' |
    xargs -n 64 mkdir
reject "$ac" projects crowded
grep -Fq 1024 err
echo 'Oversized project list refused before replay.'
