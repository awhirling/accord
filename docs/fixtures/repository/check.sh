#!/bin/sh
# Reconstruct the fixed examples in a disposable Accord store.
set -eu
umask 077
export LC_ALL=C
records=docs/fixtures/repository/records.txt
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-history.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
key() {
    ./accord put "$work" "$work/$1"
}
record() {
    printf '%s\n' "$2" > "$work/$1"
    cat "$work/$1" >> "$work/rebuilt"
}
path_atom() {
    printf p
    printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'
}

# Eight distinct parts supply two complete programs. In both programs
# the caller and helper use the same contract object.
caller=@027378efb0544b6e8ab934f4ae56f098
helper=@5437a6b4c7da4297a4812cd11e503825
for part in plan_label public contract guarded advance_label private advance_body unguarded; do
    IFS= read -r line
    record "$part" "$line"
done < "$records"
render_program() {
    printf '(apace 0)\n'
    printf '(fn %s %s %s %s %s)\n' "$caller" "$(cat "$work/plan_label")" \
        "$(cat "$work/public")" "$(cat "$work/contract")" "$(cat "$work/$1")"
    printf '(fn %s %s %s %s %s)\n' "$helper" "$(cat "$work/advance_label")" \
        "$(cat "$work/private")" "$(cat "$work/contract")" "$(cat "$work/advance_body")"
}
render_program guarded > "$work/base"
render_program unguarded > "$work/edit"
test "$(./accord key "$work/base")" = '681 he1e3d246cff5e33cb33c78e06fb6592daa1388750f294f62768a95785c267fba'
test "$(./accord key "$work/edit")" = '644 hcf9ec3690b6336cffa4fea67b482561ef27ac08b8a23a2a9964a768cc2a1cbfa'
{ printf '(apace 0)\r\n'; tail -n +2 "$work/base"; } > "$work/layout"

# Optional integration with an Apace checkout supporting scoped proposals.
if [ -n "${APACE_ROOT:-}" ]; then
    (
        cd "$APACE_ROOT"
        export APACE_TASK_DIR="$work/tasks"
        author=apps/author/apace-author
        cmp verification/fixtures/base.apace "$work/base"
        cmp verification/fixtures/a.apace "$work/edit"
        "$author" canon "$work/layout" > "$work/canonical"
        cmp "$work/base" "$work/canonical"
        "$author" focus "$work/base" plan_write > "$work/focus"
        base=$(awk 'NR==1 {print $2}' "$work/focus")
        task=$(printf '(task remove_guard (base %s) (mode develop) (write plan_write body) (preserve exports))' \
            "$base" | "$author" issue "$work/base")
        printf '(change %s (task %s) (set plan_write (body (call step size sent count))))' \
            "$base" "$task" | "$author" propose "$work/base" "$task" > "$work/draft"
        cmp "$work/edit" "$work/draft"
        if "$author" focus "$work/layout" plan_write "$task" > "$work/unexpected" 2> "$work/error"; then
            exit 1
        fi
        grep -Fq 'Stale snapshot' "$work/error"
    )
fi

definition() {
    record "$1" "(definition 0 fn (label $(key "$2")) (export $(key "$3")) (contract $(key contract)) (body $(key "$4")))"
}
definition d0 plan_label public guarded
definition advance advance_label private advance_body
definition d1 plan_label public unguarded
record g0 "(graph 0 (apace 0) ($caller $(key d0)) ($helper $(key advance)))"
record g1 "(graph 0 (apace 0) ($caller $(key d1)) ($helper $(key advance)))"

printf 'A write may fill the buffer.\n' > "$work/guide"
printf '\000\377\015\012' > "$work/old"
printf '\000\376\015\012' > "$work/new"
files() {
    asset="(file $(path_atom assets/probe.bin) plain $(key "$2"))"
    guide="(file $(path_atom guide.txt) plain $(key guide))"
    src="(source $(path_atom src/plan.apace) (members $caller $helper) $3)"
    record "$1" "(files 0 $asset $guide $src)"
}
files f0 old canonical
files f2 new canonical
files fp old "(verbatim $(key layout))"
record s0 "(snapshot 0 (graph $(key g0)) (files $(key f0)))"
record s1 "(snapshot 0 (graph $(key g1)) (files $(key f0)))"
record s2 "(snapshot 0 (graph $(key g1)) (files $(key f2)))"
record sp "(snapshot 0 (graph $(key g0)) (files $(key fp)))"

project=@00000000000000000000000000000001
checkpoint() {
    printf '%s\n' "$7" > "$work/note"
    event=$(printf '@%032d' "$2")
    actor=$(printf '@%032d' "$5")
    record "$1" "(revision 0 (project $project) (event $event) (parent $3) (snapshot $(key "$4")) (author $actor) ($6) (checkpoint $(key note)))"
}
checkpoint r0 10 none s0 2 start 'Start the planner.'
checkpoint r1 11 "$(key r0)" s1 3 edit 'Remove the redundant guard.'
checkpoint r2 12 "$(key r1)" s2 2 edit 'Change one probe byte.'
checkpoint r3 13 "$(key r2)" s0 2 "restore $(key r0)" 'Restore the starting project.'
cmp "$records" "$work/rebuilt"
test "$(key sp)" = '169 h46621b8fb094776779295b306192f3e1fee6690a2682070508c2705255045ed6'
test "$(key r3)" = '464 h6edbc9963cf179057e0ed204da8cf2b88b9504b17d0a0f1207f874591c0901e5'
for file in "$work/objects/"*; do
    ./accord get "$work" "${file##*/}" > "$work/copy"
    test "$(./accord key "$work/copy")" = "${file##*/}"
done
printf 'Planner sources, file maps, snapshot keys and four checkpoint revisions match.\n'

# Construct the same snapshots from files in a separate, empty object store.
# None of the hand-built objects above can help satisfy these reads.
db="$work/independent"
root="$work/project"
mkdir -p "$db" "$root/assets" "$root/src"
cp "$work/guide" "$root/guide.txt"
save_project() {
    cp "$work/$2" "$root/src/plan.apace"
    cp "$work/$3" "$root/assets/probe.bin"
    actual=$(./accord snapshot "$db" "$root" --file guide.txt --source src/plan.apace --file assets/probe.bin)
    test "$actual" = "$(key "$1")"
}
save_project s0 base old
save_project s1 edit old
save_project s2 edit new
save_project sp layout old
rm -r "$root"
recover() {
    snapshot=$(key "$1")
    ./accord checkout "$db" "$snapshot" "$work/$1.tree"
    cmp "$work/$2" "$work/$1.tree/src/plan.apace"
    cmp "$work/$3" "$work/$1.tree/assets/probe.bin"
    cmp "$work/guide" "$work/$1.tree/guide.txt"
    ./accord program "$db" "$snapshot" > "$work/program"
    cmp "$work/${4:-$2}" "$work/program"
}
recover s0 base old
recover s1 edit old
recover s2 edit new
recover sp layout old base

# The same file map F0 renders different bytes under G0 and G1.
s0=$(key s0)
s1=$(key s1)
s2=$(key s2)
sp=$(key sp)
printf '~ fn plan_write.body %s\n~ source "src/plan.apace" bytes\n' "$caller" > "$work/expected"
./accord diff "$db" "$s0" "$s1" > "$work/changes"
cmp "$work/expected" "$work/changes"
./accord diff "$db" "$s0" "$s1" --json > "$work/report"
grep -Fq "\"parts\":{\"body\":{\"before\":\"$(key guarded)\",\"after\":\"$(key unguarded)\"}}" "$work/report"
grep -Fq "\"key\":\"$(key base)\",\"layout\":\"canonical\"" "$work/report"
grep -Fq "\"key\":\"$(key edit)\",\"layout\":\"canonical\"" "$work/report"
test "$(./accord diff "$db" "$s1" "$s2")" = '~ file "assets/probe.bin" bytes'
test "$(./accord diff "$db" "$s0" "$sp")" = '~ source "src/plan.apace" layout canonical -> verbatim bytes'
printf '~ fn plan_write.body %s\n~ file "assets/probe.bin" bytes\n~ source "src/plan.apace" bytes\n' \
    "$caller" > "$work/expected"
./accord diff "$db" "$s2" "$s0" > "$work/changes"
cmp "$work/expected" "$work/changes"
./accord diff "$db" "$s0" "$s0" > "$work/changes"
test ! -s "$work/changes"

# All references are valid keys but the verbatim file still has the guard.
mixed=$(printf '(snapshot 0 (graph %s) (files %s))\n' "$(key g1)" "$(key fp)" | ./accord put "$db")
if ./accord diff "$db" "$s1" "$mixed" --json > "$work/changes" 2> "$work/error"; then exit 1; fi
test ! -s "$work/changes"
grep -q 'disagrees with graph' "$work/error"
if ./accord checkout "$db" "$mixed" "$root" 2> "$work/error"; then exit 1; fi
grep -q 'disagrees with graph' "$work/error"
test ! -e "$root"
printf 'All four planner snapshots reconstructed and compared from their keys.\n'

# Publish the actual history in the independent store. Match every byte
# of the fixture, including the LF at the end of each intent note.
publish() {
    event=$(printf '@%032d' "$2")
    actor=$(printf '@%032d' "$5")
    printf '%s\n' "$7" | ./accord "$6" "$db" "$project" "$4" --event "$event" \
        --author "$actor" --parent "$3" --note - > "$work/receipt"
    test "$(./accord head "$db" "$project")" = "$(key "$1")"
    ./accord get "$db" "$(key "$1")" > "$work/revision"
    cmp "$work/$1" "$work/revision"
}
r0=$(key r0)
r1=$(key r1)
r2=$(key r2)
r3=$(key r3)
publish r0 10 none "$s0" 2 checkpoint 'Start the planner.'
publish r1 11 "$r0" "$s1" 3 checkpoint 'Remove the redundant guard.'
publish r2 12 "$r1" "$s2" 2 checkpoint 'Change one probe byte.'
publish r3 13 "$r2" "$r0" 2 restore 'Restore the starting project.'
test "$(./accord resolve "$db" "$project" "$r1")" = "$s1"
test "$(./accord resolve "$db" "$project" "$r2")" = "$s2"
test "$(./accord resolve "$db" "$project" "$r3")" = "$s0"
event=$(printf '@%032d' 12)
printf 'Change one probe byte.\n' | ./accord checkpoint "$db" "$project" "$s2" --parent "$r1" \
    --event "$event" --author "$actor" --note - > "$work/retry"
test "$(cat "$work/retry")" = \
    "{\"event\":\"$event\",\"status\":\"committed\",\"revision\":\"$r2\",\"snapshot\":\"$s2\",\"head\":\"$r3\"}"
if ./accord checkpoint "$db" "$project" "$s1" --event "$(printf '@%032d' 14)" \
    --author "$actor" --parent "$r0" > "$work/stale" 2> "$work/error"; then exit 1; fi
test ! -s "$work/stale"
grep -q 'stale parent' "$work/error"
printf 'Published planner checkpoints and restore match all four revision keys.\n'
