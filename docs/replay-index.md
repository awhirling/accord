# How Accord resumes replay

The [history reader](../src/history.apace) has two independent ways to save work. A marker lets it skip transition decisions. A private index also lets it skip expanding the events and rebuilding the definition table. Either can be discarded. Neither belongs to the store.

## Accepting a prefix

1. [Load the index](../src/resume-state.apace) for this installation, store and project. Check its file identity, header, checksum path and exact length. Check the project ID, every recorded loose dependency and both pack files, including whether a loose name could shadow a packed object.
2. Walk the catalog from newest to oldest. A marker must match an ordered sequence of keys covering at least the indexed prefix. Separately match the checksum in the index to the exact row of its catalog page. The link to the previous page is part of that checksum. Two catalogs can share a head and disagree about unchanged receipts.
3. Only [`inc_prefix`](../src/resume.apace) activates the index. It writes the checked header to scratch vector 5, row 0. Until then the count at byte 20 stays zero. An unsuccessful probe can leave data in memory, so never infer a hit from a table's length.
4. Expand the remaining rows and start replay at the saved event count. Keep the original event positions when indexing the suffix. [Lookups](../src/resume-lookup.apace) search its buckets first, then the saved buckets. Decode an old event from its locator only when requested. An unreadable bucket or locator must never be interpreted as a missing receipt. A bad index page causes one retry without the index. A bad object still fails verification.

When the [refresh interval](checkpoints.md#incremental-verification) expires, the reader skips step 3 and builds a longer index. The marker can still save transition checks. A full replay ignores both shortcuts.

## Recognizing an unchanged pack

The [pack check](../src/resume-pack.apace) uses the descriptors held for the replay. After checking the history, Accord creates the private file `next`. Its creation supplies a filesystem timestamp. Both pack files must be on that device, owned by this account, regular, mode `0400` and have a single link. Both their change and modification times must strictly precede that timestamp. A tie is ambiguous. A missing fractional change time or reference time also rules out the shortcut.

Accord records the two file versions only after these checks. It rechecks both open files and the object directory before publishing the index and before accepting it on a read. A replacement, permission change, size change or timestamp mismatch invalidates the saved versions. Restoring the modification time after an ordinary write still changes the status change time. Each lookup verifies the bytes it returns against the object key.

If the files are ineligible when publishing, Accord can instead fingerprint both files and repeat those scans on each use. The [scan budget](../src/resume.apace) is 8 MiB or 1 KiB per event, whichever is larger, measured in whole KiB. A larger pack can still use the file versions. Without either option, Accord checks individual objects during replay.

These versions describe ordinary changes on a trusted local filesystem. They cannot detect every form of storage damage. [Full checks](checkpoints.md#incremental-verification) bypass the private index.

## Reading an event

The [event layout and decision codes](../history.apace) are shared by the standalone history worker and the command-line program. The [event codec](../src/events.apace) converts a stored checkpoint into a 512-byte working row. Only the codec knows where fields occur in the stored text. The row and the decision packet below are temporary values.

Use `event_layout` to find the parent, operand, author, note and restore flag that make up a request. The operand is a snapshot for a checkpoint or an earlier revision for a restore. The request ends just before the event ID. The rest of the row holds the ID, selected snapshot, revision key, action, unchanged and retry flags, bucket links and object locator.

Use the [event helpers](../src/event-layout.apace) for decisions. In particular, `ev_missing` means that a search found no event. `ev_unreadable` means a lookup failed. Treating the second case as a miss could accept an event twice. `ev_decision` returns the saved action for a revision and the unchanged decision for a receipt that left the head alone. `ev_advances` excludes both unchanged receipts and exact retries.

[`hist_packet`](../src/history.apace) and `decide` use the same `decision_layout`. It derives the following boundaries from the request size and key width.

| Bytes | Input to the decision |
| --- | --- |
| 0–300 | Proposed request |
| 301–601 | Previous request with the same event ID, or zeros |
| 602–676 | Head revision |
| 677–751 | Head snapshot |
| 752–826 | Restore target snapshot |
| 827 onward | Pairs of previous ID status and requested kind, up to 1,024 pairs |

The [packet tests](../tests/stream.draft) supply these bytes independently of the layout helpers. They cover all eleven worker decisions, including a retry differing only in the final request byte. The worker uses literal array capacities and several literal contract bounds. Check the worker signature, packet bounds and row access contracts together when changing a layout.

## Private file layout

Each installation has its own cache directory. The index slot uses the project ID with a leading `p` in place of `@`, followed by the store device and inode. A writer creates `next`, writes the records described below and [appends checksums](../src/resume-pages.apace). After closing the file it publishes it under `0 h` followed by the hexadecimal root digest. A missing or interrupted publication costs another replay. Cache permissions and the installation directory determine who can supply saved decisions.

### Checking a page

Split the records into 4,096-byte pages. If there is more than one page, append the 32-byte SHA-256 digest of each page in order. Repeat on the appended bytes until one page remains. Hash that page to get the root. Each level can end with a short page. Hash exactly the bytes present, without padding the file. A single-page index needs no extra bytes. The 1 GiB limit allows at most three levels of checksums.

[`ri_header`](../src/resume-pages.apace) reads the first page, derives the table lengths from bounded counts and checks the exact file size including every checksum level. It verifies the page against the filename before reserving table space. For any other page, [`ri_path`](../src/resume-pages.apace) compares the page digest with the corresponding entry in its parent, then checks the parent up to the same root. The descriptor stays open for this attempt, so replacement cannot mix two files.

Scratch vector 15 holds verified records at their file row numbers. Vector 13 tracks which pages are present. Vector 14 keeps the most recent checksum page and its digest at each height. A [log](../src/resume-lookup.apace) checks the locator pages it needs before printing anything. This lets it recover from a damaged page without emitting partial or duplicate JSON. An unused page can stay damaged until a command needs it. A full check ignores this file.

### Record layout

Records are 512 bytes. Integers are little-endian 32-bit words. [`pack_layout` and `replay_layout`](../src/resume-layout.apace) give byte offsets in the first record. Scratch word lookups divide these offsets by four.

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
| 384, 388, 392 | In memory only. Open index descriptor, total record bytes and first locator row |
| 400, 468 | In memory only. Published filename and page failure flag |

A version records the device, inode and size as low and high words, then the status change and modification times as seconds (low and high words) and nanoseconds. The last three words are the mode, link count and owner ID.

[`ri_tables`](../src/resume-index.apace) writes the remaining records in this order. Keep [`inc_bytes`](../src/resume-state.apace) in sync with the table sizes. `ri_size` adds the checksum levels for the file size limit and the existing-index check.

| Table | Scratch vector while recording → restored | Items per record |
| --- | --- | --- |
| Event and revision bucket heads | 1 and 2 → 15 on demand | 128 per table |
| Lifetime IDs and their bucket heads | 8 and 9 → 8 and 9 for new transitions | 16 IDs or 128 heads |
| Event locators and chain links | Decoded events → 15 on demand | 42 triples |
| Loose dependency keys | 12 → 15 before replay | Six 75-byte keys |

A triple holds the object locator followed by the previous event and revision bucket links. Links are one-based, with zero ending a chain. The high bit of a locator marks an unchanged receipt so a bounded log can count revisions before reading the objects. With that bit cleared, locators 1 through 16,777,216 identify pack rows. Subtract 16,777,217 from larger locators to get a zero-based loose key index. Loose references include non-event dependencies and can repeat.

Before expanding the events, [`inc_prepare`](../src/resume-loose.apace) accounts for loose pages already seen and allows at most one distinct event per packed object. If even this lower bound exceeds 32,768 loose references, it disables recording. Dependencies read later can also exhaust the budget. In that case `inc_track` marks the count invalid so a partial index cannot be saved. Verification continues in both cases.

[Page tests](../tests/index-pages.edit) exercise every checksum depth. [Read budgets](../tests/pack-reads.draft) check actual bytes and recovery after damage. [Replay tests](../tests/resume.draft) instrument event expansion independently of the public counters. [Packed history tests](../tests/packed-history.draft) cover sealed pages, loose objects and retries across compaction.
