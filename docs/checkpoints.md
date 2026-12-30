# Accord · Local checkpoints

A snapshot identifies project contents. A revision identifies a particular save in a project's history. Two revisions can select identical contents. Keep the **revision key** you started from when preparing an edit. Keep the **snapshot key** for comparing or recovering files.

Checkpoints are private drafts. Accord verifies the snapshot structure and its objects. A checkpoint carries no approval, compilation result or behavioral guarantee. Only checkpoint history is implemented.

## Commands

Start with the [two-checkpoint example](../readme.md#keep-local-history). Use full, quoted keys. Each ID is `@` followed by 32 lowercase hexadecimal digits.

| Command | Result |
|---|---|
| `./accord id` | Generate one fresh project, author or event ID. Use a separate ID for each role. |
| `./accord head STORE PROJECT` | Print the current revision key, or `none` for an empty history. |
| `./accord verify-history STORE PROJECT [--full]` | Verify the history and report the head and event counts as JSON. |
| `./accord checkpoint STORE PROJECT SNAPSHOT --parent P --author A --event E [--note FILE]` | Save an existing snapshot and print its receipt. Use `none` for the first parent. |
| `./accord restore STORE PROJECT TARGET --parent P --author A --event E [--note FILE]` | Select the exact snapshot of an earlier revision on this chain. Print the receipt. |
| `./accord receipt STORE PROJECT EVENT` | Retrieve a saved result and the current head. An unknown event fails. |
| `./accord log STORE PROJECT` | Print a JSON array of revisions, newest first. Each entry includes the author, event, parent, snapshot, note key and action. Restores include their target. |
| `./accord resolve STORE PROJECT REVISION` | Print the snapshot key for a revision in this project. |

The note is an ordinary [object](objects.md). Omit it for an empty note or pass `--note -` for standard input. Accord preserves every byte, including any final newline. Use `./accord get STORE NOTE_KEY` to read a note from the log.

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

Every history command can reuse the initial sequence of events that this build already verified. If another installation added two events, Accord can replay just those two. It checks the full ordered sequence of record keys, including unchanged receipts. Two catalogs with the same head can contain different receipts.

```sh
./accord verify-history "$store" "$project"
./accord verify-history "$store" "$project" --full
```

Both commands report `head`, `events`, `revisions`, `reused` and `replayed`. An unchanged save counts as one event and zero new revisions. The last two counts add up to `events`. Use `--full` to ignore the index and replay from the root. A successful replay can refresh the index.

Accord still reads the catalog and checks the length and digest of each retained object. It [batches those checks](objects.md#who-handles-each-step) and reads event details from the verified record bytes. For the reused portion it skips reconstructing source graphs and rerunning transition decisions. It resumes with the original definition kinds and the last revision in which each ID appeared, so a deleted ID stays reserved. Verification time still grows with retained bytes, especially for histories with many large, distinct files.

The [index](../verification.c) lives in the trusted installation's private `.build/verified` directory. Keep that directory under the same control as the executables. It contains object keys and definition identity information. Exclude it when sharing a store. The checksum detects accidental damage. Anyone who can rewrite the verifier's private files can change its decisions.

Missing, incompatible or damaged indexes cause a replay. A changed verifier build or a different catalog prefix also requires replay. Indexes are optional and limited to 16 MiB of data per store and project. An interrupted refresh can cost a later replay. It cannot select a head. To discard indexes, remove `.build/verified` with Accord idle. No migration or changes to the project store are needed.

## Storage and recovery

Use a trusted local store owned by one account. The author ID records attribution. The account controls storage and can alter it. Keep an independent backup of the whole store, including hidden directories, while writers are idle.

Each project has one checksummed catalog in `objects/.checkpoints-PROJECT/catalog`. Its first line is the object key of the remaining bytes. Those bytes are `(checkpoints 0 PROJECT)` followed by the ordered event record keys, one line each, all terminated with LF. Each key selects an immutable [revision](repository.md#revision-history) or a receipt with the same fields and the leading tag `unchanged`. The last revision determines the head. This version keeps every published object and limits a catalog to 16 MiB.

1. [History verification](../history.c) checks the catalog, parent links, event bindings, notes and snapshots before returning a result. [Apace](../history.apace) checks retries, parent identity, restore eligibility and definition identity on replay and publication.
2. The writer saves the note and event record and stages the complete next catalog. The [storage adapter](../catalog.c) takes an exclusive directory lock and compares the current catalog byte for byte with the verified one. Any change restarts the decision with the captured request.
3. A single rename installs the first project directory or replaces its catalog. The writer synchronizes the directories before acknowledging. Readers take a shared lock to capture a complete catalog. This requires a local filesystem supporting advisory locks, atomic rename and file and directory synchronization.

An interrupted writer can leave unreferenced objects or staging directories. They cannot elect a head. If verification fails, preserve the store and recover the damaged objects from an independent copy. Accord never skips a damaged revision. Loss or rollback of an entire project directory requires independent records to detect.

The [planner fixture](repository-examples.md) checks the revision keys. [History tests](../tests/history.sh) cover competing writers and offline recovery. [Interruption tests](../tests/recovery.sh) stop a test build during publication and check the result from a new process. [Incremental tests](../tests/incremental.sh) compare independent installations with full replay and exercise index loss and object damage.
