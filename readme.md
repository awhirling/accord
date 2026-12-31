# Accord

Accord is a local version control system under development for [Apace](https://github.com/awhirling/apace) projects. The goal is for people and agents to work from independent snapshots and combine verified changes without managing branches by hand.

**Accord can save, compare and recover project snapshots and keep local checkpoint history.** Each snapshot combines an Apace program with its source layout and ordinary files. Checkpoints let you revisit an earlier version or restore it as a new revision. [Verified acceptance](docs/repository.md#revision-history) is still a design.

## Build

All commands run in one Apace program. Use a trusted checkout of [Apace `47a1705`](https://github.com/awhirling/apace/tree/47a1705ccebb1306aa34ec8f4eac1907b77c7233247e9822ea4035a9e985bf39) or a compatible newer version and a native compiler B for [Apple silicon](https://github.com/awhirling/apace/blob/main/compiler/macos/readme.md#first-build-with-docker) or [Linux x86-64](https://github.com/awhirling/apace/blob/main/compiler/readme.md#rebuild-from-source). Apace's [process target](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md) uses Apple's command line tools on macOS, or a native assembler and linker through `cc` with glibc on Linux.

If you have a [portable Apace installation](https://github.com/awhirling/apace/tree/47a1705ccebb1306aa34ec8f4eac1907b77c7233247e9822ea4035a9e985bf39#use-apace-in-another-project), pass the directory printed by `apps/build.sh`. You can then build and test Accord without an Apace checkout.

```sh
./build.sh --tools "$HOME/apace-tools"
./tests/run.sh
```

If you built `apace-author` in a sibling Apace checkout, you can use its copy of compiler B directly.

```sh
./build.sh ../apace/apps/author/.build/compiler
./tests/run.sh
```

Otherwise run `./build.sh PATH_TO_COMPILER_B PATH_TO_APACE_CHECKOUT`. The second argument defaults to `../apace`. The [launcher](accord) runs `.build/accord`. The executable needs no compiler, other Accord programs, Git, network or Apace checkout at runtime. Rebuild after moving the installation so its [private cache](docs/checkpoints.md#incremental-verification) uses the new location.

**Start with a disposable local store.** For a store created by an earlier build, [check a copy first](#using-an-existing-store).

## Save and recover a project

From the Accord checkout, save the object store source and this guide. Keep keys quoted, including the space inside each one.

```sh
set -eu
umask 077
store=$(mktemp -d)
snapshot=$(./accord snapshot "$store" . --source store.apace --file readme.md)
./accord verify-snapshot "$store" "$snapshot"
./accord files "$store" "$snapshot"
./accord checkout "$store" "$snapshot" "$store/recovered"
cmp store.apace "$store/recovered/store.apace"
cmp readme.md "$store/recovered/readme.md"
./accord program "$store" "$snapshot" > "$store/canonical.apace"
```

| Command | Result |
|---|---|
| `./accord snapshot STORE ROOT [--source PATH] [--file PATH] …` | Save the selected paths relative to `ROOT` and print one snapshot key. |
| `./accord verify-snapshot STORE 'KEY'` | Check all referenced objects, source bindings and file layouts. Print the key on success. |
| `./accord diff STORE 'BEFORE' 'AFTER' [--json]` | Show which definitions and files changed between two snapshots. |
| `./accord files STORE 'KEY'` | List each path, its role and whether it is executable in a JSON array. |
| `./accord read STORE 'KEY' PATH` | Write one file's exact bytes to standard output. |
| `./accord replace STORE 'KEY' PATH [FILE]` | Save a new snapshot with [one file changed](docs/snapshots.md#replace-one-file). Omit `FILE` to read standard input. |
| `./accord apply-program STORE 'KEY' [PROGRAM]` | [Apply changed program parts](docs/snapshots.md#apply-a-program-across-source-files) to their original source files and print the new snapshot key. |
| `./accord checkout STORE 'KEY' DEST` | Recover exact files and executable modes into a new directory. Its parent must exist. |
| `./accord program STORE 'KEY'` | Emit one canonical program in definition ID order after verifying the whole snapshot. |

Repeat `--source` for files belonging to one program and `--file` for everything else, including binary assets. Only listed paths are saved. A snapshot records contents without advancing any history. See the [snapshot guide](docs/snapshots.md) for limits and recovery behavior.

## Compare snapshots

Continuing the example above, edit the recovered copy of the guide and save the project again.

```sh
printf '\nLocal edit.\n' >> "$store/recovered/readme.md"
next=$(./accord snapshot "$store" "$store/recovered" --source store.apace --file readme.md)
./accord diff "$store" "$snapshot" "$next"
```

This prints `~ file "readme.md" bytes`. An Apace body edit also names the function and its stable ID. Use [`--json`](docs/snapshots.md#comparison) for the old and new keys of each changed part, file details and ordered source members.

## Keep local history

Start a project with the two snapshots from the example above. Keep the project and author IDs for future sessions. Choose a fresh event before each new save.

```sh
project=$(./accord id)
author=$(./accord id)
event=$(./accord id)
./accord checkpoint "$store" "$project" "$snapshot" --parent none --author "$author" --event "$event"
first=$(./accord head "$store" "$project")

edit=$(./accord id)
printf 'Update the guide.\n' | ./accord checkpoint "$store" "$project" "$next" \
    --parent "$first" --author "$author" --event "$edit" --note -
./accord log "$store" "$project"
```

Each save checks the revision you started from. If you lose the reply, use `./accord receipt "$store" "$project" "$edit"`. To recover several replies together, run `./accord receipts "$store" "$project" --limit 10`. See [local checkpoints](docs/checkpoints.md) for retries, restore and offline recovery.

Use [`./accord projects STORE`](docs/checkpoints.md#find-a-project) to find a project by its ID or head. It verifies every published history and returns a list with event and revision counts.

Commands for a single project automatically reuse verified events. Accord can replay just the newer saves. After compaction it can usually read only the records it needs from an unchanged, read-only pack. Run `./accord verify-history "$store" "$project"` to see how many events were reused and replayed. Append `--full` to [reread the history and check every transition](docs/checkpoints.md#incremental-verification).

## Store and recover a file

```sh
set -eu
umask 077
store=$(mktemp -d)
key=$(./accord put "$store" store.apace)
./accord verify "$store" "$key"
./accord get "$store" "$key" > "$store/recovered.apace"
cmp store.apace "$store/recovered.apace"
```

Keep the full key, including the space. Quote it as one argument. Save recovered files to a fresh path, since a shell redirect truncates an existing file before Accord runs.

| Command | Result |
|---|---|
| `./accord key [FILE]` | Print the key without saving anything. |
| `./accord put STORE [FILE]` | Save the bytes and print the key. An identical write returns the same key. |
| `./accord get STORE 'KEY'` | Write the verified bytes to standard output. |
| `./accord verify STORE 'KEY'` | Check the stored bytes and print the key on success. |

Use a regular file, or omit `FILE` or pass `-` to read standard input. The limit is **16 MiB per object**. Choose an existing local directory for `STORE`. The first write creates its private `objects` directory. A failed lookup or verification exits unsuccessfully and returns no object bytes.

## Storage and compaction

Accord automatically stores differences when a similar object is available and the savings cover the extra information needed to read it. Identical objects share a key. Keep using `get` and `checkout` to retrieve the original bytes.

```sh
./accord usage "$store"
./accord compact "$store" ./packed-copy
./accord usage ./packed-copy
./accord verify-store ./packed-copy
```

`usage` reports object file sizes, including the pack index. Filesystem allocation, catalogs and private metadata are separate. `compact` builds and verifies a complete, independently writable copy at a new path outside the source. It keeps all revisions, unchanged receipts, standalone snapshots and independent objects. The original stays in place. This can help when many small objects each occupy an entire filesystem block. See [storage details](docs/objects.md#packed-copies) for limits and recovery, or [measure space and replay time](docs/measurements.md) on a disposable store.

## Backups and recovery

History grows in [pages of 2,048 events](docs/checkpoints.md#storage-and-recovery). Every save keeps its receipt, including saves that leave the head unchanged. Deleting a definition keeps its ID reserved. [Snapshot limits](docs/snapshots.md#implementation-limits) apply to each snapshot.

1. Stop writers. [Save a verified inventory](docs/objects.md#compare-a-backup-with-the-original) outside the store with `./accord verify-store STORE --manifest > inventory`. Copy the **whole store** to a private local directory, preserving permissions and hidden directories under `objects`. Leave the installation's verification cache behind.
2. Run `./accord verify-store COPY --expect inventory` to check the copy against the original. Without a saved inventory, run `./accord verify-store COPY` and compare [`./accord projects COPY`](docs/checkpoints.md#find-a-project) with your expected projects and heads. For more than 1,024 projects, run `./accord verify-history COPY PROJECT --full` for each known ID. Check any separately saved snapshots with `./accord verify-snapshot COPY 'KEY'`.
3. Recover a known snapshot into a new directory and compare its bytes and executable modes with the original. If any check fails, preserve the original store and investigate using a separate copy. A rebuild never converts or truncates history.

## Development

The [build](build.sh) assembles the root Apace programs and [source files](src) into one program. Apace supplies the [platform assembly](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md#implementation-and-tests) for operating system calls. The build keeps the matching compilers and a copy of [`apace-author`](https://github.com/awhirling/apace/blob/main/apps/author/readme.md). The [portable build test](tests/portable.sh) moves the original tools and checks that a failed rebuild leaves the installed command and stored snapshots usable.

After building with the current Apace tools, use `./build.sh --author` to work on [the source directory](src). It includes the process library, standalone programs and generated readers as read-only context. For example, inspect checkpoint publication or try an equivalent comparison in a draft.

```sh
set -eu
./build.sh --author focus ac_commit --outline
work=$(mktemp -d)
./build.sh --author focus px_less --body > "$work/view"
cat "$work/view"
base=$(awk 'NR==1 {print $2}' "$work/view")
echo '(eq 0 (call px_compare a b))' |
    ./build.sh --author replace px_less 0 "$base" --out "$work/src"
diff -ru src "$work/src" || test "$?" = 1
```

Use `./build.sh --author change --out NEW_DIR` for a proposal affecting several definitions. Append `--into NAME.apace` for additions. Each draft contains the checked `src/*.apace` files. The build regenerates the short readers and checks the whole process before returning the draft. Compare it with the current files before applying changes, then run the relevant tests.

`./build.sh --readable` prints the complete program with quoted messages and command names. Use `./build.sh --source` for the canonical form. Both omit the installation-specific cache path.

For a full compile check of the current sources, run `./tools/compile.sh "$(./tools/installed.sh)" NEW_DIRECTORY` with an unused output path. This checks the complete program against the process target and leaves the installed version untouched. The ordinary compiler used by `apace-author check` has a smaller storage limit.

Run `./tests/interoperability.sh FIRST_ACCORD SECOND_ACCORD` to exercise two independent installations on the same local stores.

The standard suite [compares the length calculation](tests/key-parts.edit) with repeated division for every allowed file size. With `apace-author` on your path, you can also check its contract and the two hexadecimal conversions directly.

```sh
for name in fs_key_length ac_digit ac_hex; do
    ./build.sh --source | apace-author scalar - "$name"
done
```

Run `./tests/assets.sh .build/accord`, `./tests/wide.sh .build/accord`, `./tests/sparse.sh .build/accord`, `./tests/long.sh .build/accord` and `./tests/packed-history.sh .build/accord` for the larger file and history cases. The long history test needs a working private cache. Run [the concurrent save test](docs/checkpoints.md#test-concurrent-saves) to exercise live writers and readers. The test suites use `sha256sum` or `shasum`.

- [Object storage](docs/objects.md) describes identity, publication and failure handling.
- [Repository design](docs/repository.md) describes how definitions, files and history fit together.
- [Planner example](docs/repository-examples.md) follows a body edit, a binary asset change and a restore through four checkpoints.

The planner examples are adapted from [Apace's write planner](https://github.com/awhirling/apace/blob/main/docs/graph-examples.md). [License](license.md)
