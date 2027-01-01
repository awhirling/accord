<p align="center">
  <img src="docs/assets/accord.svg" width="128" alt="">
</p>

<h1 align="center">Accord</h1>

Accord is a local version control system under development for [Apace](https://github.com/awhirling/apace) projects. The goal is for people and agents to work from independent snapshots and combine verified changes without managing branches by hand.

**Accord can save, compare and recover project snapshots and keep local checkpoint history.** Each snapshot combines an Apace program with its source layout and ordinary files. Checkpoints let you revisit an earlier version or restore it as a new revision. [Verified acceptance](docs/repository.md#revision-history) is still a design.

## Build

Accord, its build command and its tests are written in Apace. Use Apple silicon with Apple’s command line tools or Linux x86-64 with a native C compiler, assembler, linker and glibc. The [Apace process target](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md) provides the platform runtime.

Start at the root of a fresh Accord checkout. Put a [portable Apace installation](https://github.com/awhirling/apace#use-apace-in-another-project) on your path. Replace `APACE_TOOLS` below with the directory containing its `bin` and `lib` directories.

```text
mkdir -m 700 .build
cat tools/build.draft tools/assemble.draft tools/tests.draft tools/cli.draft | apace-process --init - > .build/build.apace
apace-process .build/build.apace .build/build
.build/build --tools APACE_TOOLS
.build/build --test
```

Alternatively, in a [built Apace checkout](https://github.com/awhirling/apace#build-the-tools), run `.build/build-process .build/c2 PROCESS_TOOLS` with a new absolute directory. Use `PROCESS_TOOLS/apace-process` for the two compiler commands above and `.build/build --process PROCESS_TOOLS` to install Accord.

For later builds, run **`.build/build`**. It keeps a private copy of the matching tools and switches `./accord` to the new executable only after a successful build. Rebuild after moving the installation so the [private cache](docs/checkpoints.md#incremental-verification) uses the new location. The executable runs without the tools, Git, network access or an Apace checkout.

**Start with a disposable local store.** For a store created by an earlier build, [check a copy first](#backups-and-recovery).

## Save and recover a project

From the Accord checkout, run `mktemp -d` and use the directory it prints for `STORE`. Save the object store source and this guide.

```text
./accord snapshot STORE . --source store.apace --file readme.md
```

Use the returned key for `SNAPSHOT`. Keep the whole key in quotes, including its space.

```text
./accord verify-snapshot STORE 'SNAPSHOT'
./accord files STORE 'SNAPSHOT'
./accord checkout STORE 'SNAPSHOT' STORE/recovered
cmp store.apace STORE/recovered/store.apace
cmp readme.md STORE/recovered/readme.md
./accord program STORE 'SNAPSHOT' > STORE/canonical.apace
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

Add a line to `STORE/recovered/readme.md` and save the recovered project again. Use the second snapshot key for `NEXT`.

```text
./accord snapshot STORE STORE/recovered --source store.apace --file readme.md
./accord diff STORE 'SNAPSHOT' 'NEXT'
```

This prints `~ file "readme.md" bytes`. An Apace body edit also names the function and its stable ID. Use [`--json`](docs/snapshots.md#comparison) for the old and new keys of each changed part, file details and ordered source members.

## Keep local history

Run `./accord id` four times to generate separate IDs for `PROJECT`, `AUTHOR`, `EVENT` and `EDIT`. Keep the project and author IDs for future sessions. Use each event ID for just one save.

```text
./accord checkpoint STORE PROJECT 'SNAPSHOT' --parent none --author AUTHOR --event EVENT
./accord head STORE PROJECT
```

Use the revision key printed by `head` for `FIRST`. To include a note, add `--note FILE` to the checkpoint command.

```text
./accord checkpoint STORE PROJECT 'NEXT' --parent 'FIRST' --author AUTHOR --event EDIT
./accord log STORE PROJECT
```

Each save checks the revision you started from. If you lose the reply, use `./accord receipt STORE PROJECT EDIT`. To recover several replies together, run `./accord receipts STORE PROJECT --limit 10`. See [local checkpoints](docs/checkpoints.md) for retries, restore and offline recovery.

Use [`./accord projects STORE`](docs/checkpoints.md#find-a-project) to find a project by its ID or head. It verifies every published history and returns a list with event and revision counts.

Commands for a single project automatically reuse verified events. Accord can replay just the newer saves. After compaction it can usually read only the records it needs from an unchanged, read-only pack. Run `./accord verify-history STORE PROJECT` to see how many events were reused and replayed. Append `--full` to [reread the history and check every transition](docs/checkpoints.md#incremental-verification).

## Store and recover a file

Use the directory from the earlier example or create a new one with `mktemp -d`. Use the key printed by `put` for `KEY`.

```text
./accord put STORE store.apace
./accord verify STORE 'KEY'
./accord get STORE 'KEY' > STORE/recovered.apace
cmp store.apace STORE/recovered.apace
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

```text
./accord usage STORE
./accord compact STORE ./packed-copy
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

The [build command](tools/build.draft) [assembles](tools/assemble.draft) the four root programs, the Apace process library and [source files](src) into one native program. `./accord` links to `.build/accord`. Run `.build/build --compile NEW_DIRECTORY` to compile a separate installation without switching the link. This checks the full program against the process target. The ordinary compiler behind `apace-author check` has a smaller storage limit.

After editing the build command itself, repeat the two compiler commands in [Build](#build) with a fresh executable path such as `.build/new-build`. After compilation succeeds, run `mv .build/new-build .build/build`. The build reads [the short reader generator](tools/short.draft) and [test suites](tests) afresh each time.

### Edit the source directory

Use `.build/build --author` to work on [the source directory](src). It includes the process library, standalone programs and generated readers as read-only context. For example, inspect checkpoint publication or try an equivalent comparison in a draft.

```text
.build/build --author focus ac_commit --outline
.build/build --author focus px_less --body
```

Copy the snapshot starting with `s` from the second view. Save `(eq 0 (call px_compare a b))` in a new file named `expression`, then use the snapshot in place of `BASE`.

```text
.build/build --author replace px_less 0 BASE --out proposed < expression
diff -ru src proposed
```

Use `.build/build --author change --out NEW_DIR` for a proposal affecting several definitions. Append `--into NAME.apace` for additions. The build regenerates the short readers and checks the whole program before returning the draft. Compare the checked files with `src` before applying changes, then run the relevant tests.

`.build/build --readable` prints the complete program with quoted messages and command names. Use `.build/build --source` for the canonical form. Both omit the installation-specific cache path.

### Run tests

The [test runner](tools/tests.draft) compiles and runs the standard suites with `.build/build --test`. To repeat one suite, add its name, for example `.build/build --test history`. Build and test commands invoke standard Unix utilities directly. Tests use `sha256sum` or `shasum` for independent checksums and `xargs -0` for long argument lists.

| Additional test | Command |
|---|---|
| [Move the tools and recover after a failed rebuild](tests/portable.draft) | `.build/build --test portable APACE_TOOLS` |
| [Share stores between two installations](tests/interoperability.draft) | `.build/build --test interoperability FIRST_ACCORD SECOND_ACCORD` |
| [Large files](tests/assets.draft), [large edits](tests/wide.draft) and [sparse edits](tests/sparse.draft) | `.build/build --test assets`, `.build/build --test wide`, `.build/build --test sparse` |
| [Long histories](tests/long.draft) and [packed copies](tests/packed-history.draft) | `.build/build --test long`, `.build/build --test packed-history` |
| [Concurrent saves](docs/checkpoints.md#test-concurrent-saves) | `.build/build --test endurance` |
| [Storage and replay time](docs/measurements.md) | `.build/build --test measure` |

The long history test needs a working private cache. The standard suite [compares the length calculation](tests/key-parts.edit) with repeated division for every allowed file size. To check its contract and both hexadecimal conversions directly, save the output of `.build/build --source` in `program.apace` and run `apace-author scalar program.apace NAME` for `fs_key_length`, `ac_digit` and `ac_hex`.

- [Object storage](docs/objects.md) describes identity, publication and failure handling.
- [Repository design](docs/repository.md) describes how definitions, files and history fit together.
- [Planner example](docs/repository-examples.md) follows a body edit, a binary asset change and a restore through four checkpoints.

The [command helpers](tools/cli.draft) and [test support](tests/support.draft) adapt [Apace’s command](https://github.com/awhirling/apace/blob/main/apps/cli.draft) and [test helpers](https://github.com/awhirling/apace/blob/main/tests/support.draft) for Accord under [Apace’s license](https://github.com/awhirling/apace/blob/main/license.md). The planner examples are adapted from [Apace's write planner](https://github.com/awhirling/apace/blob/main/docs/graph-examples.md). [License](license.md)
