#!/bin/sh
# Assemble all definitions before compiling. The result is one Apace process.
set -eu
umask 077
export LC_ALL=C
if [ "$#" != 2 ] || [ ! -x "$1/apace-process" ] || [ -z "$2" ]; then
    echo "Usage: $0 PROCESS_TOOLS NEW_DIRECTORY | --source | --readable" >&2
    exit 2
fi
here=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
root=$(CDPATH='' cd -P "$here/.." && pwd)
tools=$(CDPATH='' cd -P "$1" && pwd)
export APACE_AUTHOR_BUILD=$tools/lib
author=$tools/lib/apace-author
work=$(mktemp -d "${TMPDIR:-/tmp}/accord-build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
if [ ! -f "$tools/lib/expand.apace" ]; then
    echo 'Build Accord with Apace process tools that support quoted byte arrays.' >&2
    exit 2
fi
if ! grep -Fq '(label io_file_fits)' "$tools/lib/library.apace"; then
    echo 'Rebuild the Apace process tools to support file size limits.' >&2
    exit 2
fi
"$author" canon "$tools/lib/expand.apace" > "$work/expand"
for name in store graph compare history; do
    "$author" canon "$root/$name.apace" > "$work/$name"
done
# The original streams retain their standalone test entries. Only the CLI
# is exported by this program. Each comparison index has a 4 MiB half.
{
    printf '(apace 0)\n'
    cat "$tools/lib/library.apace"
    "$here/store.sh" "$work/store"
    # Use Apace's byte-literal reader at the graph reader's 1 MiB capacity.
    # The source offset mapper is only needed by interactive authoring tools.
    sed '
        1d
        /(label literal_origin)/d
        s/(export run)/(export)/
        s/(label scan)/(label expand_scan)/
        s/(label space)/(label expand_space)/
        s/ 4194304)/ 1048576)/g
        s/(fill u8 4194304 /(fill u8 1048576 /g
    ' "$work/expand"
    sed '1d;s/(export run)/(export)/' "$work/graph"
    sed '1d;s/(export run)/(export)/' "$work/history"
    sed '1d;s/(export run)/(export)/;s/16777216/8388608/g' "$work/compare"
    cat "$root"/src/*.apace
    awk -f "$here/short.awk" "$root"/src/*.apace
} > "$work/source"
if [ "$2" = --readable ]; then
    "$author" compact "$work/source"
    exit 0
fi
"$author" canon "$work/source" > "$work/program"
if [ "$2" = --source ]; then
    cat "$work/program"
    exit 0
fi
case $2 in /*) out=$2 ;; *) out=$PWD/$2 ;; esac
mkdir "$out"
out=$(CDPATH='' cd -P "$out" && pwd)
cache=$(mktemp -d "$out/verified.XXXXXXXX")
if [ "${#cache}" -le 252 ]; then
    expr=$(printf '%s' "$cache" | "$author" bytes 8192)
    # The absolute path belongs only to this installation. The unconfigured
    # source always replays rather than sharing a previous build's cache.
    awk -v expr="$expr" '
        $4 == "ac_cache_root)" {
            if (++found != 1 || !sub(/\(body \(fill u8 8192 0\)\)/, "(body " expr ")")) exit 1
        }
        { print }
        END { if (!found) exit 1 }
    ' "$work/program" > "$work/configured"
else
    echo 'Installation path too long for a cache binding. Using full replay.' >&2
    cp "$work/program" "$work/configured"
fi
"$tools/apace-process" --canonical "$work/configured" "$out/accord"
