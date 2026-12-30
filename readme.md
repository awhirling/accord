# Accord

Accord is a local version control system under development for [Apace](https://github.com/awhirling/apace) projects. The goal is for people and agents to work from independent snapshots and combine verified changes without managing branches by hand.

**Accord can save, compare and recover project snapshots and keep local checkpoint history.** Each snapshot combines an Apace program with its source layout and ordinary files. Checkpoints let you revisit an earlier version or restore it as a new revision. [Verified acceptance](docs/repository.md#revision-history) is still a design.

## Build

All commands run in one Apace program. Use a trusted checkout of [Apace `385fab5`](https://github.com/awhirling/apace/tree/385fab5fb9fdfb43290d415e01da5df04576245a03aef5082d4ea8e5aeb7c276) or a compatible newer version and a native compiler B for [Apple silicon](https://github.com/awhirling/apace/blob/main/compiler/macos/readme.md#first-build-with-docker) or [Linux x86-64](https://github.com/awhirling/apace/blob/main/compiler/readme.md#rebuild-from-source). Apace's [process target](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md) uses Apple's command line tools on macOS, or a native assembler and linker through `cc` with glibc on Linux.

If you have a [portable Apace installation](https://github.com/awhirling/apace/tree/3769af53e54d668e5cb46eeb4476d27ef4cceb2a6cb288944ce262822efbe833#use-apace-in-another-project), pass the directory printed by `apps/build.sh`. You can then build and test Accord without an Apace checkout.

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

Each save checks the revision you started from. If you lose the reply, use `./accord receipt "$store" "$project" "$edit"`. See [local checkpoints](docs/checkpoints.md) for retries, restore and offline recovery.

Use [`./accord projects STORE`](docs/checkpoints.md#find-a-project) to find a project by its ID or head. It verifies every published history and returns a list with event and revision counts.

Commands for a single project automatically reuse verified events. Run `./accord verify-history "$store" "$project"` to see how many events were reused and replayed. Append `--full` to [check every transition again](docs/checkpoints.md#incremental-verification).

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

## Using an existing store

The version 0 object and checkpoint formats are unchanged. Older builds cannot verify a managed file that uses [quoted byte arrays](docs/snapshots.md#selecting-files). Use expanded source if an older installation needs to read new snapshots. The Apace build has [snapshot limits](docs/snapshots.md#implementation-limits) and accepts at most [2,048 events per project](docs/checkpoints.md#storage-and-recovery), including unchanged receipts. A store from an earlier build can exceed these limits.

1. Stop writers. Keep your previous installation and an independent backup. Copy the **whole store** to a private local directory, preserving permissions and hidden directories under `objects`. Leave the installation's verification cache behind.
2. On the copy, run [`./accord projects STORE`](docs/checkpoints.md#find-a-project). Compare the list with the project IDs and heads you recorded before the copy. For more than 1,024 projects, run `./accord verify-history STORE PROJECT --full` for each known ID. Check any separately saved snapshots with `./accord verify-snapshot STORE 'KEY'`.
3. Recover a known snapshot into a new directory and compare its bytes and executable modes with the original. If any check fails, preserve the original store and continue using the previous build while you investigate. A rebuild never converts or truncates history.

## Development

The [build](build.sh) assembles the root Apace programs and [source files](src) into one program. Apace supplies the [platform assembly](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md#implementation-and-tests) for operating system calls. The build keeps the matching compilers and a copy of [`apace-author`](https://github.com/awhirling/apace/blob/main/apps/author/readme.md). The [portable build test](tests/portable.sh) moves the original tools and checks that a failed rebuild leaves the installed command and stored snapshots usable.

After building, `./build.sh --readable` prints the complete program with quoted messages and command names. Use `./build.sh --source` to get the same program in canonical form. Both omit the installation-specific cache path. This example shows how Accord publishes a checkpoint.

```sh
tools=$(./tools/installed.sh)
./build.sh --readable | APACE_AUTHOR_BUILD="$tools/lib" "$tools/lib/apace-author" focus - ac_commit
```

To check an upgrade with two existing builds, run [the compatibility tests](tests/compatibility.sh) with the paths to the older and newer commands. They create private stores and test reads, writes and retries in both directions.

```sh
./tests/compatibility.sh /path/to/previous/accord .build/accord
```

The standard suite [compares the length calculation](tests/key-parts.edit) with repeated division for every allowed file size. With `apace-author` on your path, you can also check its contract and the two hexadecimal conversions directly.

```sh
for name in fs_key_length ac_digit ac_hex; do
    ./build.sh --source | apace-author scalar - "$name"
done
```

Run `./tests/assets.sh .build/accord` and `./tests/long.sh .build/accord` for the larger file and history cases. The history test needs a working private cache. The test suites use `sha256sum` or `shasum`.

- [Object storage](docs/objects.md) describes identity, publication and failure handling.
- [Repository design](docs/repository.md) describes how definitions, files and history fit together.
- [Planner example](docs/repository-examples.md) follows a body edit, a binary asset change and a restore through four checkpoints.

The planner examples are adapted from [Apace's write planner](https://github.com/awhirling/apace/blob/main/docs/graph-examples.md). [License](license.md)
