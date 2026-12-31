# How Accord resumes replay

The [history reader](../src/history.apace) has two independent ways to save work. A marker lets it skip transition decisions. A private index also lets it skip expanding the events and rebuilding the definition table. Either can be discarded. Neither belongs to the store.

## Accepting a prefix

1. [Load the index](../src/resume-state.apace) for this installation, store and project. Check its file identity, contents and exact length. Check the project ID, every recorded loose dependency and both pack files, including whether a loose name could shadow a packed object.
2. Walk the catalog from newest to oldest. A marker must match an ordered sequence of keys covering at least the indexed prefix. Separately match the checksum in the index to the exact row of its catalog page. The link to the previous page is part of that checksum. Two catalogs can share a head and disagree about unchanged receipts.
3. Only [`inc_prefix`](../src/resume.apace) activates the loaded tables. It writes the checked header to scratch vector 5, row 0. Until then the count at byte 20 stays zero. An unsuccessful probe can leave data in memory, so never infer a hit from a table's length.
4. Expand the remaining rows and start replay at the saved event count. Keep the original event positions when indexing the suffix. [Lookups](../src/resume-lookup.apace) search its buckets first, then the saved buckets. Decode an old event from its locator only when requested. A failed read must fail the operation, including a lookup for an event that might already have a receipt.

When the [refresh interval](checkpoints.md#incremental-verification) expires, the reader skips step 3 and builds a longer index. The marker can still save transition checks. A full replay ignores both shortcuts.

## Recognizing an unchanged pack

The [pack check](../src/resume-pack.apace) uses the descriptors held for the replay. After checking the history, Accord creates the private file `next`. Its creation supplies a filesystem timestamp. Both pack files must be on that device, owned by this account, regular, mode `0400` and have a single link. Both their change and modification times must strictly precede that timestamp. A tie is ambiguous. A missing fractional change time or reference time also rules out the shortcut.

Accord records the two file versions only after these checks. It rechecks both open files and the object directory before publishing the index and before accepting it on a read. A replacement, permission change, size change or timestamp mismatch invalidates the saved versions. Restoring the modification time after an ordinary write still changes the status change time. Each lookup verifies the bytes it returns against the object key.

If the files are ineligible when publishing, Accord can instead fingerprint both files and repeat those scans on each use. The [scan budget](../src/resume.apace) is 8 MiB or 1 KiB per event, whichever is larger, measured in whole KiB. A larger pack can still use the file versions. Without either option, Accord checks individual objects during replay.

These versions describe ordinary changes on a trusted local filesystem. They cannot detect every form of storage damage. [Full checks](checkpoints.md#incremental-verification) bypass the private index.

## Private file layout

Each installation has its own cache directory. The index slot uses the project ID with a leading `p` in place of `@`, followed by the store device and inode. A writer creates `next`, closes it, computes its digest and publishes it under `0 h` followed by the hex digest. A missing or interrupted publication costs another replay. The digest detects damage. Cache permissions and the installation directory determine who can supply saved decisions.

On a cache hit, [`inc_file`](../src/resume-state.apace) reads the header first and bounds the counts against the exact file size before allocating table space. [`ri_vector`](../src/resume-index.apace) updates the digest from the same 512-byte records it stages. Only a matching digest, an exact end of file and an unchanged descriptor allow the header to reach the catalog check. A mismatch in the last record discards the whole result. Publication still checks the completed file before renaming it.

Records are 512 bytes. Integers are little-endian 32-bit words. The first record contains the following fields.

| Byte offset | Contents |
| --- | --- |
| 0–19 | Zero on disk. In memory these hold the directory, two pack descriptors, pack count and last object locator. |
| 20, 24, 28 | Counts of events, revisions and lifetime definition IDs |
| 32, 36 | Zero-based position of the head and number of loose references |
| 40, 80 | Project ID (33 bytes) and catalog checksum key (75 bytes) |
| 160, 192 | SHA-256 digests of the pack index and data in scan mode (32 bytes each) |
| 224 | One for a store without a pack |
| 225 | One to use file versions in place of pack digests |
| 228 | Zero on disk. While recording, one enables tracking of loose reads. |
| 256, 320 | Pack index and data file versions (60 bytes each) |

A version records the device, inode and size as low and high words, then the status change and modification times as seconds (low and high words) and nanoseconds. The last three words are the mode, link count and owner ID.

[`ri_tables`](../src/resume-index.apace) writes the remaining records in this order. Keep [`inc_bytes`](../src/resume-state.apace) in sync with the table sizes.

| Table | Scratch vector while recording → restored | Items per record |
| --- | --- | --- |
| Event and revision bucket heads | 1 and 2 → 13 and 14 | 128 per table |
| Lifetime IDs and their bucket heads | 8 and 9 → 8 and 9 | 16 IDs or 128 heads |
| Event locators and chain links | Decoded events → 15 | 42 triples |
| Loose dependency keys | 12 → remainder of 15 | Six 75-byte keys |

A triple holds the object locator followed by the previous event and revision bucket links. Links are one-based, with zero ending a chain. Locators 1 through 16,777,216 identify pack rows. Subtract 16,777,217 from larger locators to get a zero-based loose key index. Loose references include non-event dependencies and can repeat.

Before expanding the events, [`inc_prepare`](../src/resume-loose.apace) accounts for loose pages already seen and allows at most one distinct event per packed object. If even this lower bound exceeds 32,768 loose references, it disables recording. Dependencies read later can also exhaust the budget. In that case `inc_track` marks the count invalid so a partial index cannot be saved. Verification continues in both cases.

[Replay tests](../tests/resume.sh) instrument event expansion independently of the public counters. [Packed history tests](../tests/packed-history.sh) cover sealed pages, loose objects and retries across compaction.
