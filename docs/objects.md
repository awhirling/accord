# Accord · Immutable objects

An object is the exact sequence of bytes a successful read returns. Empty input, embedded zeroes and trailing line endings are ordinary data. A key consists of the decimal byte count, one space, `h` and the 64 lowercase hexadecimal digits of the SHA-256 digest. The CLI prints one LF after the key. That LF is outside the key.

For example, `printf abc | ./accord key` prints

```text
3 hba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

The [repository format](repository.md#object-keys) allows a 32-bit byte count. This implementation caps each input at 16 MiB. An extra byte detects overflow even on pipes. An object may later serve several roles. The consumer of a reference must still validate its expected record and links.

## Who handles each step

The [Apace CLI](../src/cli.apace) handles arguments and dispatches the object commands within the same process. [Object storage](../src/objects.apace) reads the input, checks its size and uses [store.apace](../store.apace) to compute or verify the key.

| Command | What Accord checks |
|---|---|
| `key` | Capture the complete input and compute its canonical key. |
| `put` | Capture and key the input, publish it and return the key. |
| `get` | Validate the requested key and verify all the stored bytes before sending them to stdout. |
| `verify` | Perform the same checks as `get` and return the key. |
| `verify-store` | Verify all present objects, including objects outside project histories, and replay each project. |
| `usage` | Report object counts and file lengths, including the data and index of a pack. |
| `compact` | Build an independent copy and verify its objects and published histories before publication. |

The [build](../tools/store.sh) specializes the same Apace definitions for smaller buffers so that a short record can be checked without filling a 16 MiB buffer. Only the object bytes enter the digest. The buffer size and the command that selected the bytes have no effect on the result.

## Automatic differences

Ordinary writes try to store differences for objects from 256 bytes through 16 MiB. A candidate must be a verified whole object. The new encoding must save at least 16 bytes after all metadata. The hidden `.base-*` files are disposable hints. A missing, stale or invalid hint can cost space without changing the bytes read back.

A whole file has exactly the length in its key, even when its contents resemble an encoded object. A shorter file must match the encoding for its logical size. Before returning any bytes the reader verifies the entire base, including the region replaced by the edit, and the reconstructed length and key. An ordinary write never creates a chain of differences.

### Through 1 MiB

The [writer](../src/online.apace) groups recent candidates by content and size. Checkpoint events can use a base only from the same project. A difference contains `ACCORDD1`, a one-byte base key length, the complete base key padded to 74 bytes with zeros and a [copy and insert stream](../src/pack-delta.apace).

Each instruction starts with a byte. Bit 7 selects copy from the base when set or literal insertion when clear. The low seven bits give the length. Zero introduces a three-byte little-endian length of at least 128. A copy then gives a three-byte little-endian base offset. An insertion gives exactly that many literal bytes. Each operation must fit both its input and the remaining output. The stream must end exactly when the requested output is complete.

### Above 1 MiB

The [large object writer](../src/wide.apace) keeps a hint for a recent whole base in each size range. The boundaries are 1.5, 3, 6 and 12 MiB. It finds the longest common prefix, then the longest common suffix without overlap. One replacement byte takes 92 bytes of storage. If the two files are the same length, Accord can also keep several separate runs of changed bytes. Replacing the first and last byte then takes 105 bytes. Both forms use one verified whole base. A read can take longer because Accord checks the base and the result.

Both formats start with an eight-byte tag, a one-byte key length and a zero-padded 74-byte base key. Both objects must exceed 1 MiB. All counts and positions below are little-endian 32-bit integers.

- **Single edit** (`ACCORDW1`). Two counts give the common prefix and suffix lengths in bytes. The remaining bytes are the literal middle, which can be empty. The 91-byte header, base length and target length determine the exact file length. This format handles insertions and deletions too.
- **Separate edits** (`ACCORDS1`). A count from 2 through 1,013 precedes a table of byte positions and lengths, followed by the literal bytes for each run in order. Every run is nonempty, fits the result and starts and ends on a differing byte. Bytes outside the runs come from the same position in the base.

A table entry takes eight bytes, so the writer keeps gaps of up to eight identical bytes inside a run. It splits at longer gaps until the table fills. The final run then extends to the last differing byte. The table and fixed fields together take at most 8,191 bytes. The writer chooses separate edits only when they beat a single edit and save at least 16 bytes over a whole file. The reader checks the exact table and payload length and rebuilds the run boundaries before returning the result.

## Publication

Use a trusted local store directory with ordinary filesystem semantics for private files, hard links and directory synchronization. Accord opens `objects` relative to that directory and requires it to belong to the current user with no group or other access. Loose objects have full keys as their names. Hidden staging names cannot pass key validation.

1. Capture input once. Compute its key from that buffer and keep it for publication. A caller importing changing files must supply a consistent view of the intended contents.
2. A large object already on disk can be checked for an exact match immediately. For a new object, create a private staging file exclusively in the object directory. Write the selected encoding, make the file read-only, synchronize it and close it.
3. Create the final name with a hard link. This operation cannot replace an existing entry. If another writer won, open that entry without following links, require a regular file and compare its decoded length and bytes against the keyed buffer. Equality verifies the existing bytes. On disagreement, fail and leave the existing entry untouched.
4. Remove the staging name and synchronize the directory before returning the key. A failed final sync or lost reply may leave a complete object visible. Retrying with identical bytes is safe.

A killed writer can leave a staging file. Accord ignores those names. A read verifies the buffer it will return. Damage blocks that read. A write never repairs damaged bytes in place. Read-only modes help prevent accidental edits, but the local account controls the store and can remove its files. Keep independent backups.

Publication here covers one object. The [checkpoint catalog](checkpoints.md#storage-and-recovery) publishes the head and receipt together after synchronizing the required objects. Include the hidden checkpoint directories when copying the store.

## Packed copies

`accord compact STORE DEST` requires a new destination outside the source tree. The [builder](../src/compact.apace) locks the source object directory while taking an inventory and copying the published catalogs. Checkpoint publication and individual object links use the same lock. Writers can continue after capture. A later write belongs to the source alone. For an exact cutover, stop writers before capture and confirm the copied heads before switching paths.

Accord includes every object, even without a published reference. Objects above 1 MiB stay loose and retain their stored encoding. Accord copies every large object before checking those copies, so a base may come after an object that uses it. The [writer](../src/pack-write.apace) considers recent objects before older ones. A packed record can be a whole object or a delta against another entry in the same pack. At most two delta steps are allowed, each saving at least 16 bytes. A lookup reconstructs at most three objects of up to 1 MiB each. The [reader](../src/pack-read.apace) verifies every intermediate key and length. The [build](../tools/short.awk) specializes the same readers for small records.

When choosing a base for an ordinary object, the writer groups candidates by a sample 24 bytes into the object. Files with a common header can then keep separate bases. For objects shorter than 32 bytes or an empty slot, the writer uses the beginning of the object instead. The two tables together use 1.25 MiB of temporary memory. Checkpoint events require a base from the same project. The order of the source objects can affect the size of the copy.

During a replay or audit, the [reader](../src/pack-view.apace) keeps one immutable index and data pair open for the active object directory. Each lookup checks the matching row and the decoded object. A [short-lived cache](../src/base-cache.apace) can reuse a base already verified through this open pack. Hits require the same data file descriptor, exact index ordinal and expected depth. Replacing a slot can only force another read. There are 256 slots for values up to 512 bytes and 16 for larger values up to 128 KiB. Larger bases are always read directly. The reader releases the cached bytes and closes both files at the end of the operation. Compaction closes the source pair before opening the new pair to check the copy.

Repeated searches through the [pack index](../src/pack-index.apace) share search hints while the same file pair is open. The reader allows one 4-byte slot per indexed object, up to 1,048,575 slots covering the first 20 levels of binary search. Slots are allocated in groups of 128, starting at slot 1. The table takes 512 bytes for up to 127 objects and at most 4 MiB. Each occupied slot holds three leading bytes from a checked row. Different prefixes choose a direction. Equal prefixes always require reading the row and comparing the full key. Closing the pack discards the hints.

The private destination contains two immutable files under `objects`.

* `.pack-data` concatenates payloads without padding.
* `.pack-index` starts with `ACCORDIX`, then the version (1) and entry count as little-endian 32-bit integers. [Entries](../src/pack-index.apace) sort by raw digest and then numeric logical length. Each contains 32 digest bytes followed by six little-endian 32-bit fields giving the decoded size, stored size, one-based base ordinal (zero for a whole object), depth and the low and high halves of the data offset.

Accord reads every resulting object, checks the index and data coverage, and runs a full replay of every project before exclusively renaming the staged directory. Failed writes cannot replace an existing destination. An interruption can leave a private `.accord-pack-new-*` directory or a complete published copy. Check the destination before retrying. The source is never pruned. New writes alongside a pack use normal automatic differences. A later compaction can combine both layers into a fresh copy.

The inventory holds at most 16,777,216 objects and requires memory proportional to their count. Compaction also uses the project inventory limit of 1,024 projects. Keep enough free space for both copies. A damaged base can affect more than one object, so retain independent backups.

`accord usage STORE` reads file sizes and index metadata. Its JSON counts loose and packed entries by encoding. `logical_bytes` sums original object lengths. `stored_bytes` sums `loose_bytes`, `pack_bytes` and `index_bytes`. It excludes hints, catalogs, staging files and filesystem allocation overhead. Use `verify-store` to check the contents.

## Verify a store

Run `accord verify-store STORE` on a live store or a backup. Success prints one JSON record such as `{"objects":125,"projects":2}`. An existing empty directory is an empty store. A missing directory or failed check exits unsuccessfully without a success record.

The [audit](../src/audit.apace) captures the inventory and current project catalogs together under the publication lock. It releases the lock before reading immutable payloads and replaying histories. Writers can continue while the check runs. The result covers the captured inventory. Run the command again to include later publications. It leaves the store and the installation's verification cache unchanged.

Accord checks the pack layout, verifies every captured object's length and key, and follows all references from published histories. This includes full replay even for projects verified earlier. Check a standalone snapshot's references with `accord verify-snapshot STORE 'KEY'`. A missing object or project with no surviving reference can only be detected by comparing with an independent inventory. Keep the expected project IDs, heads and any standalone keys with your backup records.

### Compare a backup with the original

Stop writers for an exact comparison. Save the inventory outside both directories. Check that each command succeeds before using its output.

```sh
set -eu
umask 077
./accord verify-store "$store" --manifest > inventory
./accord compact "$store" ./backup
./accord verify-store ./backup --expect inventory
```

The [inventory](../src/manifest.apace) records logical contents, independent of encoding, file location, hints and cache state. Both options perform the full audit. `--manifest` prints the inventory instead of the count report. `--expect FILE` compares every byte against a regular file, including the final line and EOF, before printing counts. A missing project, extra object, changed catalog or incomplete file fails the comparison. Keep the inventory in a trusted location. It exposes project IDs and object keys and cannot establish authenticity by itself.

If a comparison fails at a line, the diagnostic gives its number, starting at 1 for the header. Inspect that position in the saved inventory and in a fresh `--manifest` from the same idle store. One missing object can shift every later line. A failure to open the file or extra bytes after the terminator have separate messages.

The first line is `accord-inventory 1`. Next comes one object key per line in digest order, breaking ties by numeric length. Finally each project has a line containing its ID, a space and the checksum key from the first line of its active catalog, in project ID order. The last line is `end`. Each line ends with LF. Run `diff` on two successful inventories to see the exact changes.

The same object and project limits apply as for compaction. The audit keeps the inventory and active catalog pages in memory. In the default mode it releases the object inventory before replay, then processes one history at a time. For `--manifest` and `--expect`, the [inventory writer](../src/manifest.apace) keeps only the verified keys during replay. It puts up to six keys into each 512-byte record, remembers where the large objects begin and merges the two sorted sections when replay succeeds. It can reuse the start of the table because it always reads a group before writing its keys. Both modes wait for all histories to pass before printing anything. The [audit tests](../tests/audit.sh) cover damage to unreferenced objects, delta bases, packed entries and old revisions.

## Checks

Run `./tests/run.sh` from the checkout. For larger binary edits, also run [`./tests/wide.sh .build/accord`](../tests/wide.sh) and [`./tests/sparse.sh .build/accord`](../tests/sparse.sh). The [suite](../tests/run.sh) checks digest vectors against `sha256sum` or `shasum`, binary round trips, competing writers, damaged objects, invalid names, size limits and an interrupted staging write. The [planner fixture](repository-examples.md#replay-the-records) exercises the same store with known keys for parts, definitions, file maps, snapshots and revisions.
