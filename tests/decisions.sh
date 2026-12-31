#!/bin/sh
# Pin the standalone worker's packet independently of the layout constructors.
# The caller supplies a temporary directory containing the history executable.
set -eu
cd "$1"
packet() {
    dd if=/dev/zero of=input bs=827 count=1 2>/dev/null
    write 75 s         # proposed snapshot or restore target
    write 150 @        # author
}
write() {
    printf '%b' "$2" | dd of=input bs=1 seek="$1" conv=notrunc 2>/dev/null
}
expect() {
    ./history <input >out
    if [ "$(od -An -v -tu1 out | tr -d '[:space:]')" != "$1" ] || [ "$(wc -c <out)" -ne 1 ]; then
        echo "Expected history decision $1" >&2
        exit 1
    fi
}
packet
expect 1               # first revision
write 300 '\001'
expect 0               # no ancestor to restore
write 300 '\000'
write 602 p            # head revision
expect 7               # stale parent
write 0 p
expect 2               # edit
write 677 s            # current snapshot already matches
expect 4
write 300 '\001'
write 752 t            # snapshot of an earlier revision
expect 3
write 752 s
expect 4
# Retry comparison covers all 301 bytes, including the restore flag.
dd if=input of=request bs=301 count=1 2>/dev/null
dd if=request of=input bs=301 seek=1 conv=notrunc 2>/dev/null
expect 5
write 601 '\000'
expect 6
packet
write 827 '\001\002'  # changed kind
expect 8
write 827 '\003\001'  # retired ID
expect 9
write 827 '\000\001'
expect 1
write 829 '\000'      # incomplete binding
expect 10
packet
dd if=/dev/zero bs=2048 count=1 2>/dev/null | tr '\000' '\001' >>input
expect 1
write 2874 '\002'     # last binding in the largest packet
expect 8
echo 'Checkpoint packet boundaries and all decision codes passed.'
