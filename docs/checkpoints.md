# Accord · Local checkpoints

A snapshot identifies project contents. A revision identifies a particular save in a project's history. Two revisions can select identical contents. Keep the **revision key** you started from when preparing an edit. Keep the **snapshot key** for comparing or recovering files.

Checkpoints are private drafts. Accord verifies the snapshot structure and its objects. A checkpoint carries no approval, compilation result or behavioral guarantee. Only checkpoint history is implemented.

## Commands

Start with the [two-checkpoint example](../readme.md#keep-local-history). Use full, quoted keys. Each ID is `@` followed by 32 lowercase hexadecimal digits.

| Command | Result |
|---|---|
| `./accord id` | Generate one fresh project, author or event ID. Use a separate ID for each role. |
| `./accord projects STORE` | Verify every published history and list project IDs, heads and counts in ID order. |
| `./accord head STORE PROJECT` | Print the current revision key, or `none` for an empty history. |
| `./accord verify-history STORE PROJECT [--full]` | Verify the history and report the head and event counts as JSON. |
| `./accord checkpoint STORE PROJECT SNAPSHOT --parent P --author A --event E [--note FILE]` | Save an existing snapshot and print its receipt. Use `none` for the first parent. |
| `./accord restore STORE PROJECT TARGET --parent P --author A --event E [--note FILE]` | Select the exact snapshot of an earlier revision on this chain. Print the receipt. |
| `./accord receipt STORE PROJECT EVENT` | Retrieve a saved result and the current head. An unknown event fails. |
| `./accord receipts STORE PROJECT [--limit N] [--before EVENT]` | Print receipts for every save, newest first, including unchanged checkpoints and restores. |
| `./accord log STORE PROJECT [--limit N] [--before REVISION]` | Print a JSON array of revisions, newest first. Each entry includes the author, event, parent, snapshot, note key and action. Restores include their target. |
| `./accord resolve STORE PROJECT REVISION [--with-head]` | Print the snapshot key for a revision in this project. Add `--with-head` to include the current revision and its snapshot. |

The note is an ordinary [object](objects.md) of up to 16 MiB. Omit it for an empty note or pass `--note -` for standard input. Accord preserves every byte, including any final newline. Use `./accord get STORE NOTE_KEY` to read a note from the log.

## Compare an earlier revision with the head

Use `--with-head` to look up both versions during one verified pass through the history. The three lines give the requested snapshot, the current revision and the current snapshot, in that order. This also works after a restore or an unchanged save.

```sh
set -eu
pair=$(./accord resolve "$store" "$project" "$revision" --with-head)
{
    IFS= read -r base
    IFS= read -r parent
    IFS= read -r current
} <<EOF
$pair
EOF
./accord diff "$store" "$base" "$current"
```

Use `--parent "$parent"` when saving a change based on the current snapshot. Another writer can advance the head after the read. If the save fails with a stale parent, repeat the comparison before trying again.

## Page through history

Use `--limit` to bound the number of revisions printed. To continue, pass the last entry’s `revision` as `--before`. This key stays valid when another save advances the head. The next page starts with the preceding revision. Unchanged saves consume no space on a page.

For example, print the ten revisions just before the current head of a project with at least one checkpoint.

```sh
current=$(./accord head "$store" "$project")
./accord log "$store" "$project" --before "$current" --limit 10
```

Without `--limit`, the log includes all remaining revisions. An empty page prints `[]`. The limit must be a decimal integer from 1 through 4,294,967,295 without leading zeros. Use each option at most once, in either order. A cursor must name a revision in this project. Accord still verifies the entire history before printing a page.

To recover several replies at once, use `receipts`. It returns a JSON array with the same fields as individual `receipt` lookups. Every item reports the head at the time of this read. The `revision` field still identifies the result of the original save. Several events can have the same revision. Pass the last **event ID** as the next cursor, including when the save left the head unchanged.

```sh
./accord receipts "$store" "$project" --limit 10
./accord receipts "$store" "$project" --before "$event" --limit 10
```

Each page requires one verification pass. If another writer publishes between pages, older events retain their order and the reported head can advance.

## Find a project

Run `./accord projects STORE` to recover a project ID or check a copy of a store before an upgrade. It prints a JSON array with one entry per project. Each entry has `project`, `head`, `events` and `revisions`. An empty store returns `[]`.

The [reader](../src/projects.apace) replays each published history from the beginning without using or changing the verification cache. It checks the whole list before printing it. A malformed project name, a damaged history or more than 1,024 projects causes the command to fail without a list. Larger stores can still use `verify-history` for individual projects.

For a consistent inventory, stop writers or use an idle copy. Discovery and each catalog read take separate shared locks. Check the list against independently recorded heads to detect a missing project or an older copy. Use `verify-snapshot` separately for snapshots outside checkpoint history.

## Read or restore

Continuing the example, inspect the first revision and compare it with the current one before restoring.

```sh
current=$(./accord head "$store" "$project")
before=$(./accord resolve "$store" "$project" "$current")
original=$(./accord resolve "$store" "$project" "$first")
./accord diff "$store" "$before" "$original"
./accord checkout "$store" "$original" "$store/first-copy"
```

These reads leave the head alone. To record a restore, use the same parent you just inspected.

```sh
restore_event=$(./accord id)
./accord restore "$store" "$project" "$first" \
    --parent "$current" --author "$author" --event "$restore_event"
./accord log "$store" "$project"
```

The restore adds a child of `current` that selects the whole project from `first`. Every intervening revision stays readable. Working files are untouched. A restore requires a strict ancestor in this project. It can recover a retired definition ID from that revision. An ordinary edit cannot reuse a deleted ID or change the kind of an existing definition.

## Retries and conflicts

Choose the event ID **before** issuing a save and keep it with the exact request until the outcome is known. A JSON receipt contains `event`, `status`, `revision`, `snapshot` and `head`.

- `committed` names the new revision. `unchanged` names the observed parent when its contents already matched. Both outcomes reserve the event. Only committed revisions appear in the log.
- After a lost reply, look up the receipt or repeat the command with the same parent, operation, snapshot or restore target, author and note bytes. An exact retry returns the original result. The separate `head` field can name a later revision. Reusing an event with different inputs fails.
- A fresh event requires the exact current parent. If another edit won, inspect its revision and reconsider your candidate before submitting a new event. A restore to identical bytes still invalidates older parents.

## Incremental verification

Accord can reuse decisions for the initial sequence of events already verified by this installation. If another installation added two events, Accord can replay just those two. It matches the exact order of record keys, including unchanged receipts. Two catalogs with the same head can contain different receipts.

```sh
./accord verify-history "$store" "$project"
./accord verify-history "$store" "$project" --full
```

Both commands report `head`, `events`, `revisions`, `reused` and `replayed`. An unchanged save counts as one event and zero new revisions. The last two counts add up to `events`. Use `--full` to replay every transition from the root. A successful full replay can create a missing index. If a private index of the expected size already exists, Accord leaves it in place. Ordinary reads check each page they use.

**What gets reused?** Accord keeps a [private index](replay-index.md) for the verified part of each project. It can restore the head, revision count and definition history, including retired IDs. Logs, receipts, retries and restores look up old events as needed.

If you verify a history and then add two saves, the next check can expand just those two events. The same installation may already have verified their transitions when it saved them. The `reused` count describes transition decisions, so it can exceed the number of events covered by the index.

**What gets checked every time?** Accord checks the private index header, the order of catalog entries and each [loose object](../src/resume-loose.apace) used by the indexed history. It checks that no loose file takes precedence over a packed object. It reads the index in small pages and checks each one against the saved checksum. Damage in an unused page can go unnoticed until a command needs it. Accord then retries without the index. For an unchanged, read-only pack it can check the identity, size, permissions and change times of both files, then read just the records needed for the command. It still verifies the contents of every record it reads. A log without a limit can visit the entire history.

**When should I run a full check?** A quick check relies on the filesystem reporting changes. It can miss damage to unread bytes if the metadata stays the same. Use `verify-history --full` to recheck all objects in one history or [`verify-store`](objects.md#verify-a-store) to check everything, including unreferenced objects. Use the full store check when validating a backup.

**When does the index grow?** The first check may take longer because it builds the index. Accord periodically expands the history again to include newer saves. The [refresh interval](../src/resume.apace) starts at 64 new events, grows with the history and stops at one catalog page (2,048 events). An index with more than 16,384 loose references stays in place to leave room for new objects. Accord falls back to ordinary replay if an index is missing, damaged or busy. It skips creating an index for more than 32,768 loose references, if a required scan would be disproportionate to the project's history or if the process file size limit would prevent the write. `--full`, `projects` and `verify-store` always replay from the beginning. Only single-project commands can populate the cache.

**Ordinary replay.** Without a matching index, Accord checks each event and note. It can still skip transition decisions for a verified prefix. For a previously verified snapshot it follows the graph and file map directly, checking definition records, parts, verbatim sources and ordinary files by their exact keys. A new suffix or proposed write also rebuilds the history of definition IDs. Full replay reconstructs and parses the sources again. The [dependency table](../src/dependencies.apace) compares the complete key in up to four neighboring slots. When those slots fill, a later visit can require another read. Every replay starts with a fresh table. A damaged object can block a read even if the entire history was verified before.

Accord counts entries as it follows page links from newest to oldest. It stops at a verified prefix or the first page. It reads the remaining events and notes in order, then checks transitions from oldest to newest. A later revision in the same catalog cannot serve as a restore target.

For a read fully covered by the cache, Accord uses its scratch space for up to 16,416 previously checked snapshot keys. A collision requires checking the other snapshot and replacing that entry. For a full replay, a new suffix or a write, the same space holds the membership of up to 16 recently reconstructed snapshots. For a repeated snapshot it looks up the same definition IDs and checks their current status, including retirement. It also remembers the note keys of the last 16 verified events. Both shortcuts require an exact object key. They apply during full replay too. The next command checks those objects again.

The [cache](../src/cache.apace) uses a fresh private directory under `.build` for each installation. A marker records the checksum of a verified prefix for one store and project. That checksum covers the link to previous pages. A marker can still match a sealed page after the next save starts a new page. Keep the directory under the same control as the executable, outside stores and tracked projects. Anyone who can rewrite its markers or indexes can change which decisions Accord reuses.

An absent, unusable or mismatched marker causes replay. If the absolute cache path exceeds 252 bytes, the build warns and every command uses full replay. An interrupted cache update can cost a later replay. It cannot move a head. Rebuilding starts with an empty cache and leaves the store untouched. Rebuild after moving the installation because the executable records the cache location.

## Storage and recovery

Use a trusted local store owned by one account. The author ID records attribution. The account controls storage and can alter it. Keep an independent backup of the whole store, including hidden directories, while writers are idle.

The mutable catalog at `objects/.checkpoints-PROJECT/catalog` holds up to **2,048 events per page**. The first line is the object key of the remaining bytes. The first page starts with `(checkpoints 0 PROJECT)` after the checksum. Each subsequent line holds one immutable [revision](repository.md#revision-history) or unchanged receipt key in order. Every line ends in LF. The last revision determines the head.

When the next save would overflow a page, Accord stores the entire full catalog, including its checksum, as an immutable object. The new catalog starts with a checksum, `(checkpoints 1 PROJECT)`, the previous page’s object key and the new event key, each on its own line. Every linked page must be full. A missing, truncated or reordered page fails verification. Exact retries reuse their original result even across page boundaries.

[Replay](../src/replay.apace) reserves one 512-byte record per event key on pages it expands. A single page needs no staging. For longer replays, Accord temporarily keeps the checked sealed pages in the same table. Each takes at most 302 records including a header. Once it knows the number of rows on these pages, Accord resizes the table and expands up to 2,048 records per sealed page, starting from the end so the writes cannot overwrite a page still needed. The resize briefly needs room for both allocations.

The [identity table](../src/identities.apace) grows independently. Deleting a definition keeps its ID reserved. Available memory, disk and 32-bit counters still bound a history. Accord rejects a history that exceeds a bound or cannot be verified in full.

1. Readers capture a complete catalog under a shared directory lock. [History verification](../src/history.apace) checks parent links, [event records](../src/events.apace), notes and snapshots. The [transition rules](../history.apace) govern retries, required parents, restores and definition identity.
2. The writer saves the note and event record and prepares the next catalog. Under an exclusive directory lock, [catalog publication](../src/catalog.apace) compares the current catalog byte for byte with the verified one. If another writer won, Accord rechecks the captured request against the new history. Continued contention can end the attempt.
3. The writer stages the replacement. A single rename installs the first project directory or replaces its catalog. The writer synchronizes the directories before acknowledging. This requires a local filesystem supporting advisory locks, atomic rename and file and directory synchronization.

An interrupted writer can leave unreferenced objects or staging directories. They cannot elect a head. A lost reply or a failed sync after the rename can leave a complete new catalog. Check the receipt or retry the exact request. If verification fails, preserve the store and recover damaged objects from an independent copy. Accord never skips a damaged revision. Detecting loss or rollback of an entire project directory requires independent records.

The [planner fixture](repository-examples.md) checks the revision keys. [History tests](../tests/history.sh) cover competing writers and offline recovery. [Interruption tests](../tests/recovery.sh) stop a disposable Apace build during publication and check the result from a new process. They cover process interruption only. Persistence after power loss depends on the filesystem and storage device. [Incremental tests](../tests/incremental.sh) compare independent installations and exercise marker loss and object damage. The [long history test](../tests/long.sh) checks 8,193 events across five pages, exact retries and restores across page boundaries, damage to sealed ancestors and a sequence of 129 revisions.

## Test concurrent saves

Run the [endurance test](../tests/endurance.sh) after building Accord. It creates a temporary store, submits each checkpoint or restore through the native command and checks every receipt against a journal of successful replies.

```sh
./tests/endurance.sh .build/accord
./tests/endurance.sh .build/accord 2140
```

The default run makes 64 saves. The longer run crosses the first page boundary and starts a concurrent compaction at the rollover. The test also races duplicate requests and reads against publication, tries a different note under an existing event ID and retries the first event on a packed copy. A reader or concurrent copy must see a complete history from just before or just after the save. The test checks event counts even when an unchanged save leaves the head in place.

Allow several minutes for the longer run. Each save verifies the history accumulated so far. Doubling the number of saves can roughly quadruple the work. Use the [long history test](../tests/long.sh) for a quicker check of multiple page boundaries.
