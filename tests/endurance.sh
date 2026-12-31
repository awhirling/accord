#!/bin/sh
# Exercise real publication at every step, with readers and duplicate
# requests running concurrently. All stores are disposable.
set -eu
umask 077
export LC_ALL=C
usage() { echo "Usage: $0 NATIVE_ACCORD [EVENTS]" >&2; exit 2; }
[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -x "$1" ] || usage
case $1 in /*) ac=$1 ;; *) ac=$PWD/$1 ;; esac
total=${2-64}
case $total in ''|0*|*[!0-9]*|???????????*) usage ;; esac
[ "$total" -le 4294967295 ] || usage
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-endurance.XXXXXXXX")
trap 'wait; rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
work=$(CDPATH='' cd -P "$work" && pwd)
cd "$work"
mkdir db tree
project=$("$ac" id)
author=$("$ac" id)
printf 'original\000\377' > tree/file
a=$("$ac" snapshot db tree --file file)
printf 'edited\000\377' > tree/file
b=$("$ac" snapshot db tree --file file)
test "$a" != "$b"

# Compare the complete history with the acknowledged prefix. An unchanged
# event advances the event count even when two prefixes have the same head.
stats() {
    printf '{"head":"%s","events":%d,"revisions":%d,"reused":0,"replayed":%d}\n' "$1" "$2" "$3" "$2"
}
check_prefix() {
    "$ac" verify-history "$1" "$project" --full > observed
    if cmp -s observed current; then
        through=$i tip=$head
    else
        test "$1" = racing
        cmp observed previous
        through=$((i - 1)) tip=$parent
    fi
    awk -v last="$through" -v tip="$tip" '
        NR <= last {
            sub(/"head":"[^"]*"/, "\"head\":\"" tip "\"")
            rows[NR] = $0
        }
        END {
            printf "["
            for (i = last; i > 0; i--) printf "%s%s", rows[i], (i > 1 ? ",\n" : "]\n")
        }
    ' journal > expected
    "$ac" receipts "$1" "$project" > observed
    cmp expected observed
}
submit() {
    "$ac" "$action" db "$project" "$target" --parent "$parent" \
        --author "$author" --event "$event" --note "$1"
}
i=0 head=none last=none revisions=0
while [ "$i" -lt "$total" ]; do
    parent=$head
    stats "$parent" "$i" "$revisions" > previous
    i=$((i + 1))
    event=$(printf '@%032d' "$i")
    printf 'note %d\000\377' "$i" > note
    action=checkpoint
    if [ "$((i % 17))" -eq 0 ]; then
        action=restore target=$first snapshot=$a
    else
        if [ "$((i % 3))" -eq 0 ]; then snapshot=$last
        elif [ "$last" = "$a" ]; then snapshot=$b
        else snapshot=$a
        fi
        target=$snapshot
    fi

    copy= retry= reader=
    if [ "$((i % 503))" -eq 31 ] || { [ "$i" -gt 1 ] && [ "$((i % 2048))" -eq 1 ]; }; then
        "$ac" compact db racing & copy=$!
    fi
    if [ "$((i % 11))" -eq 0 ]; then
        submit note > duplicate & retry=$!
    fi
    if [ "$((i % 7))" -eq 0 ]; then
        "$ac" head db "$project" > during & reader=$!
    fi
    submit note > result
    if [ -n "$retry" ]; then wait "$retry"; cmp result duplicate; fi
    head=$(sed -n 's/^.*"head":"\([0-9]* h[0-9a-f]*\)"}$/\1/p' result)
    test -n "$head"
    if [ "$i" -eq 1 ]; then first=$head; cp note initial; fi
    if [ "$snapshot" = "$last" ]; then
        outcome=unchanged
        test "$parent" = "$head"
    else
        outcome=committed
        test "$parent" != "$head"
        revisions=$((revisions + 1))
    fi
    printf '{"event":"%s","status":"%s","revision":"%s","snapshot":"%s","head":"%s"}\n' \
        "$event" "$outcome" "$head" "$snapshot" "$head" > wanted
    cmp wanted result
    cat wanted >> journal
    last=$snapshot
    stats "$head" "$i" "$revisions" > current
    if [ -n "$reader" ]; then
        wait "$reader"
        seen=$(cat during)
        test "$seen" = "$parent" || test "$seen" = "$head"
    fi
    if [ -n "$copy" ]; then
        wait "$copy"
        check_prefix racing
        rm -rf racing
    fi
    if [ "$((i % 41))" -eq 0 ]; then
        if submit initial > wrong 2> err; then exit 1; fi
        test ! -s wrong
        grep -q 'different request' err
    fi
    if [ "$((i % 256))" -eq 0 ]; then printf 'Checked %d saves.\n' "$i"; fi
done

check_prefix db
"$ac" verify-store db --manifest > inventory
"$ac" compact db packed
"$ac" verify-store packed --expect inventory > counts
check_prefix packed
event=$(printf '@%032d' 1)
"$ac" checkpoint packed "$project" "$a" --parent none --event "$event" \
    --author "$author" --note initial > late
"$ac" receipt db "$project" "$event" > original
cmp late original
"$ac" verify-store packed --expect inventory > after
cmp counts after
printf 'Verified %d events, %d revisions and every receipt in both copies.\n' "$i" "$revisions"
