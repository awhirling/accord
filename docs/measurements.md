# Measuring Accord storage and replay

Run the [local benchmark](../tests/measure.draft) after building Accord.

```text
.build/build --test measure
```

The benchmark builds a temporary store, changes one label in a program with 32 definitions across 32 revisions and keeps 32 ordinary files unchanged. It creates a packed copy, checks the head, prints `usage` for each store and times three pairs of full and cached checks. The `full real` and `cached real` lines report elapsed seconds. It verifies the cache counts and removes its scratch data. The benchmark requires an installation with a working private verification cache.

An Apple silicon run stored 191,492 logical bytes in 87,170 object bytes on ordinary writes. The packed copy used 72,304 payload bytes and a 14,408-byte index. Most of the space benefit of packing this project came from replacing hundreds of separate files with two files. File sizes alone miss that effect. The median warm check took about 90 ms on the original and 100 ms on the copy. Workload, available memory, filesystem and CPU affect these results.

## Where the bytes go

A second experiment used 16 versions of [Accord’s object worker](../store.apace) split into three source files. Each revision changed the batch bound and 16 bytes of a 64 KiB binary file. Four unchanged saves and a restore brought the history to 21 events, each with a note. A standalone file snapshot and six unrelated 16 KiB objects had no published head.

The table groups the original logical bytes by content. The last column includes the index entry for each object. The 16-byte pack header appears only in the total.

| Content | Objects | Logical bytes | Automatic writes | Packed bytes |
|---|---:|---:|---:|---:|
| Binary file versions | 16 | 1,048,576 | 69,764 | 69,067 |
| Verbatim source | 18 | 115,340 | 14,163 | 11,678 |
| Independent objects | 6 | 98,304 | 98,304 | 98,640 |
| Graphs | 17 | 24,084 | 3,953 | 3,660 |
| Definition parts | 59 | 21,215 | 12,268 | 12,278 |
| File maps | 17 | 15,477 | 4,584 | 4,288 |
| Definitions | 29 | 9,565 | 9,013 | 6,045 |
| Revisions | 17 | 6,656 | 5,425 | 4,735 |
| Snapshots | 17 | 2,888 | 2,888 | 3,382 |
| Unchanged receipts | 4 | 1,568 | 1,341 | 1,264 |
| Notes | 21 | 700 | 700 | 1,447 |
| **Total** | **221** | **1,344,373** | **222,403** | **216,500** |

For the same keys, the sum of allocated regular-file blocks on APFS, including catalogs and hints, fell from 2,031,616 bytes with whole objects to 1,089,536 with automatic differences and 225,280 in the packed copy. Allocation here means `st_blocks × 512` per regular file. It excludes directory blocks and does not measure shared extents. Localized changes to the binary file account for much of the saving. Unrelated files may gain little or even cost slightly more in a pack.

| Same 21 events | Full replay | Warm verification |
|---|---:|---:|
| Whole objects | 262 ms | 98 ms |
| Automatic differences | 345 ms | 166 ms |
| Packed copy | 458 ms | 230 ms |

Times are medians of five runs after warm-up on the same Apple silicon host. The order of the three stores rotated between trials. In this case repeated reconstruction costs time. All 221 objects were recovered and compared, and the checks included 16 checkouts, the standalone snapshot, full replay, 21 receipts and three exact retries.

## What to measure next

The 34 graphs and file maps together needed 39,561 logical bytes and 7,948 bytes in the pack including index entries. A separate tree representation would add a second way to find and verify members. Measure larger, frequently edited indexes and the cost of comparing two snapshots before adding that complexity. For small projects, faster reconstruction of shared bases and fewer repeated file opens are more promising targets.

## Keeping a pack open during replay

An Apple silicon run used a packed store with 12,553 objects and seven projects. One project alternated between two snapshots for 2,048 revisions. Across five timed pairs after warm-up, the median cached replay went from 274 ms with per-lookup opens to 217 ms with the [pack files held open](../src/pack-view.apace) for one replay. Full replay went from 290 to 237 ms. The equivalent loose history took 153 and 152 ms on a cached read.

On the 21-event workload above, the cached packed check changed much less, from 231 to 227 ms. The reader still searches the index and reconstructs and checks the requested bytes. These measurements compare one machine and data set. They are not timing assertions for the test suite.

## Whole repositories

A local import took the 66 first-parent commits through [Apace 9f67a8a](https://github.com/awhirling/apace/tree/9f67a8a) and 28 through [Accord d7fa8cd](https://github.com/awhirling/accord/tree/d7fa8cd). Each commit became a checkpoint with the tracked files as ordinary files, preserving executable modes. This exercises long lists of unchanged files. The two projects shared a store with 1,358 objects covering 14,248,887 logical bytes. Ordinary writes used 10,579,193 bytes, and the verified packed copy used 7,332,060 bytes including its index.

On Apple silicon, the cached check for Apace took a median of 4.14 seconds with a single location per file key and 1.51 seconds with four possible locations per key. For the packed copy the times were 4.82 and 2.02 seconds. These changes also included the bounded cache of verified pack bases. The smaller Accord project saw little difference on loose objects, 526 and 533 ms. Each pair ran four times in alternating order after warm-up while other tests were active. All returned the same heads and counts.

The [pack writer](../src/pack-write.apace) now samples ordinary objects beyond the opening bytes so unrelated files with a shared header can keep separate bases. Repacking these 1,358 objects in two different orders on Apple silicon reduced the stored sizes from 7,332,060 to 5,745,694 bytes and from 8,650,579 to 6,285,277 bytes. With all loose modification times set equal, the result went from 8,354,504 to 6,328,567 bytes. Each copy passed `verify-store --expect` against the same inventory. Edits that change both samples can still miss a useful base.

## Editing large files

On Apple silicon, two files of 2 MiB and 16 MiB and a second version of each took 37,748,736 object bytes when stored whole. With automatic differences they took 18,874,552 bytes. Each file contained the byte values 0 through 255 repeated. Its second version changed one byte a third of the way through.

Over five trials, the median time to store the edited 16 MiB file rose from 782 to 1,522 ms. Reading it took 1,474 ms, up from 776 ms. A full audit of all four versions took 2,455 ms, up from 1,709 ms. Copying them with `compact` took 2,533 ms, down from 3,553 ms. These timings include a check of the entire base even where the new version overwrites it. The [large file tests](../tests/wide.draft) exercise the size savings and check that a damaged base prevents reading its dependents.

### Edits spread across a file

On Apple silicon, replacing the first and last byte of a 2 MiB object previously cost another 2 MiB. The [sparse writer](objects.md#above-1-mib) stored the same change in 105 bytes. In five paired runs, median write time rose from 123 to 209 ms and read time rose from 100 to 194 ms. An edit at one quarter and three quarters of the file went from 1,048,668 bytes to 105 bytes. Those writes took 229 and 219 ms and reads took 185 and 194 ms respectively.

A separate 16 MiB exercise replaced 25 evenly spaced bytes including both ends. It stored 312 bytes. With 1,013 replacements the result was 9,204 bytes. Beyond that count the final run includes any remaining gaps, so cost depends on their size. [The regression test](../tests/sparse.draft) crosses the table limit and checks a complete recovery.

### Reconstructing a file map

Full replay of those 66 Apace revisions took a median of 8.74 seconds before staging short entries and 3.18 seconds after. The packed copy took 9.68 and 4.10 seconds respectively. These were five interleaved runs of `verify-history --full` on Apple silicon with the same compiler and store. Each replay returned the same counts and head. Cached verification already skips reconstruction of previously verified maps.

The [reader](../src/recover.apace) copies an ordinary file’s key straight from the map. When the decoded path and key fit in 170 bytes, it can update the 2 MiB project buffer in place. A batch holds 192 writes, including two count bytes and a 20-byte table row. Unused writes set the third count byte to zero, as the file count cannot exceed 1,024. Longer entries and managed sources use the general insertion routine. The [snapshot tests](../tests/snapshots.draft) cross both the batch boundary and the first carry in the file count.

### Selecting many paths

A snapshot of 1,024 five-byte files with a common 53-byte filename prefix took 2.13 seconds before changing path selection and 1.58 seconds after. With a common 185-byte prefix, the times were 3.42 and 1.87 seconds. These are medians of six alternating warm runs per version on Apple silicon. Short names saw little change. The [path selector](../src/paths.apace) searches sorted names and checks directory entries from both ends. It still checks the full spelling, file identity and metadata of every selected path.

### Returning to earlier snapshots

A read covered by a verified prefix can use the membership workspace for snapshot lookups. One test saved 1,024 revisions cycling through 17 one-file snapshots, with the same note on every revision. A list of 16 recent snapshots had to reopen every map. With the [new lookup](../src/replay.apace), median verification time over five interleaved warm runs on Apple silicon fell from 632 to 86 ms. For a packed copy it fell from 612 to 95 ms.

A second test alternated two snapshots for 2,048 revisions. The same comparison took 158 and 151 ms for loose objects, 169 and 164 ms for packed objects. This change helps most when revisions revisit many earlier snapshots. A lookup must match the entire snapshot key. The [incremental tests](../tests/incremental.draft) check that two keys selecting the same slot cannot hide a missing file.

### Verifying stored bytes

The [object worker](../store.apace) needs a sum that wraps at 32 bits. Apace checks for overflow on ordinary addition. The helper now adds the low 31 bits of each input and combines that sum with the two original high bits using exclusive OR. This keeps the carry from the low bits and avoids a branch for every sum. The largest checked sum is 4,294,967,294.

Apace’s scalar checker established the same result and no faults across all 2⁶⁴ input pairs on Apple silicon and Linux x86-64. To repeat the comparison from the Accord checkout with the [Apace tools](https://github.com/awhirling/apace#use-apace-in-another-project) on your path, run the following.

```text
git show adcb34f:store.apace | apace-author scalar - plus store.apace
```

With the same pack reader on both sides, cached replay of the 66 Apace revisions above took a median of 1.85 seconds before and 1.52 seconds after this change. For the 28 Accord revisions the corresponding times were 541 and 435 ms. These were five interleaved runs after warm-up on Apple silicon while other tests were running.

### Large histories

An independent generator built a pack of whole records with two alternating one-file snapshots, an empty note and an unchanged save every third event. This measures reads of an existing store. It leaves out the cost of publishing each save and the cost of unpacking differences.

On Apple silicon, 65,537 events covered 33 pages. Over six interleaved runs after warm-up, the median cached check took 6.24 seconds before sharing search prefixes, 5.26 seconds with those hints and 4.70 seconds with the revised addition helper too. Full replay took 7.15, 6.24 and 5.58 seconds respectively. Each version read the same history and produced the same head and counts.

A separate run compared the growing event table with [staging sealed pages](checkpoints.md#storage-and-recovery). At 65,537 events, full replay took 5.72 seconds before and 5.89 seconds after. A cached read took 5.12 and 5.03 seconds. These medians include other work running on the machine. The reason to stage pages is peak memory.

A later comparison used the same 65,537 events with staging enabled on both builds. The [event parser](../src/events.apace) now assembles one 512-byte row and checks it against the original bytes. The [object reader](../src/objects.apace) checks once for a loose object before looking in the pack. After an exact [index](../src/pack-index.apace) match, it can keep the requested key and copy the validated metadata. Over eight alternating runs per build after warm-up, the median cached check fell from 4.72 seconds to 4.18 seconds. Full replay fell from 5.34 seconds to 4.77 seconds. Both versions returned the same head and counts.

The extra metadata lookup can cost time for loose files. A cached read of 8,193 separate files rose from a median of 517 to 529 ms on the same machine. In a packed copy of those events it fell from 552 to 495 ms. These tests measure complete verification of the same history, including all contents.

At 1,048,577 events, the last resize previously held two allocations totaling 1,536 MiB. With 512 staged pages and a one-event tail the resize needs about 588 MiB, including the new table. These figures cover only the event table. They exclude the object inventory and other process memory. The larger fixture returned 699,052 revisions, and a separate full store audit agreed with the generated inventory of 1,049,097 objects. A fully cached read still visits the records and uses memory proportional to the event count.

### Audit memory

On the same synthetic history, `verify-store --expect` checked 1,049,097 objects. Keeping [six keys per record](objects.md) during replay reduced the object table from 1,049,097 records to 174,850. During the resize both allocations can coexist. The initial inventory still needs a full record per object.

On Apple silicon the reported peak resident size went from 1,034 MiB to 680 MiB. The two audits took 133 and 141 seconds with other tests running. These are single runs. The change trades an extra pass over the keys for less memory during replay. The resulting 73,438,444-byte manifest matched the independently generated inventory byte for byte.

### Sizing the index hints

The [search hints](objects.md) now grow with the pack. On the million-event store above, increasing their maximum size from 64 KiB to 4 MiB reduced median cached replay from 60.35 to 58.09 seconds and full replay from 74.48 to 70.49 seconds. These were three alternating pairs after warm-up on Apple silicon, with other tests running. At 65,537 events the difference was small in both directions. The medians were 3.61 and 3.59 seconds for a cached read and 4.11 and 4.14 seconds for full replay. Small packs now reserve less space for hints.

### Reusing a packed history

Run `.build/build --test packed-history /path/to/other/accord` to compare two installations. The benchmark alternates which executable goes first and checks every result. Omit the final path to check correctness without timing a second installation.

On Apple silicon, three pairs of runs on 2,049 events gave median times of 100 ms for both a cached check and a head lookup before the [packed index](checkpoints.md#incremental-verification), and 10 ms for each with it. Each run of the revision log still had to visit 2,047 unchanged receipts to find the first revision. That took 110 and 80 ms respectively. The timer reports hundredths of a second.

On the 1,048,577-event synthetic store above, one cached check took 54.4 seconds before the change and 17.2 seconds with the index. Reading the latest four revisions took 52.9 and 17.3 seconds. The first full check went from 67.6 to 88.3 seconds, including the cost of fingerprinting the pack and writing a 20.2 MiB index. These were single runs of the previous build and the initial implementation on the same machine. The packed reader still scans 516 MiB of data and index bytes on each command. Neither experiment measures an ordinary loose store.

Subsequent full checks leave an existing private index of the expected size alone. On a separate 16,385-event store under Linux x86-64 emulation, the first full check took 7.33 seconds including index creation. Three alternating pairs gave medians of 5.65 seconds for a repeat full check and 1.27 seconds for a cached read, compared with 5.41 and 4.34 seconds before indexing. The [replay test](../tests/resume.draft) counts expanded records and checks that a full replay still visits every one.

A separate 32,769-event packed history under Linux x86-64 emulation compared `94f68c8` with `15695a5`. Three alternating pairs gave median cached checks of 8.67 and 2.46 seconds. Peak resident memory during those checks fell from about 197 to 182 MiB as reported by the emulator. One timed read of the latest four revisions took 8.75 and 2.44 seconds. The initial full checks took 10.63 and 13.84 seconds, including index creation in the second build. Both builds returned the expected head, counts and recent revisions.

### Histories before compaction

An 8,193-event history with each object stored separately took a median of 1.94 seconds on a cached check before indexing and 1.38 seconds afterward. The first full check went from 2.40 to 3.13 seconds and the median repeat full check from 2.26 to 2.45 seconds. This was a separate Linux x86-64 emulation run with three alternating pairs. The index held six loose keys per 512-byte row. Each check still opened the referenced loose objects and verified their bytes.

With 32,769 loose events the history already needs more than the index can hold. Skipping the attempt before expanding event records reduced median cached verification from 8.47 to 7.56 seconds over three alternating pairs under Linux x86-64 emulation. Peak resident memory reported by the emulator dropped by about 7 MiB. Both builds verified the same bytes and returned the same event count, revision count and head.

### Reusing unchanged pack files

On the 1,048,577-event synthetic store, three alternating pairs on Apple silicon gave a median cached check of 17.20 seconds with whole-pack digests and 0.741 seconds with [file versions](replay-index.md#recognizing-an-unchanged-pack). The first full checks took 85.80 and 72.12 seconds in one run each. The second build could record the file versions after replay without an additional scan. These results apply to a read-only pack on the same volume as its private index.

The [instrumented reader](../tests/pack-reads.draft) counts bytes returned to Accord. With the digest binding, a cached check read 58,749,520 bytes from the pack index and 482,796,026 from the data file. With file versions it read 72 and 390 bytes respectively. That covers the header, one index row and the head revision. Both checks returned the same head, 699,052 revisions and 1,048,577 reused events. These figures exclude the catalog and the separate 21,173,760-byte private index. They measure application reads, independent of filesystem caching and disk block size.

### Reading the private index once

Previously, the verifier read the private index to compute its digest, then read it again to restore the tables. Checking the rows during loading reduced private index reads from 42,347,520 to 21,173,760 bytes on the same million-event store. Across the pack pair and this index together, the original reader consumed 583,893,066 bytes per cached check. Reusing the pack and loading the index in one pass brought that to 21,174,222 bytes. The catalog is separate.

Three more alternating pairs on Apple silicon compared the original reader (`cd2cb26`) with both changes together. Median cached verification took 17.464 and 0.731 seconds. The first full check of the final build took 73.01 seconds. The timings come from uninstrumented executables. The [read-count test](../tests/pack-reads.draft) separately checks the private index byte count, bounds pack reads after a newer loose save and confirms full replay still visits the historical attachment.

### Reading only the index pages a command needs

On the same 1,048,577-event synthetic workload, three alternating pairs on Apple silicon compared `ed6b50c` with the [paged reader](replay-index.md#checking-a-page). Median cached verification fell from 749 ms to 6 ms. Peak resident memory during those checks fell from 37.0 to 16.8 MiB. The first full checks took 70.04 and 70.73 seconds in one run each, including creation of the index. Both readers reported the expected head and 699,052 revisions.

The [instrumented reader](../tests/pack-reads.draft) counted bytes returned by reads of the private file separately from those of the two pack files. The catalog is separate. The previous build read all 21,173,760 private bytes for each command. The new file adds 166,752 bytes of checksums (0.79%).

| Command | Private index bytes | Pack index bytes | Pack data bytes |
| --- | ---: | ---: | ---: |
| Cached verification or head | 12,640 | 72 | 390 |
| Latest four revisions | 12,640 | 352 | 2,341 |
| Resolve the first revision | 29,024 | 128 | 716 |
| Look up the first receipt | 65,888 | 520 | 3,449 |
| Retry the first checkpoint | 69,984 | 520 | 3,449 |

These counts depend on the locations of the records and bucket collisions. This workload has no loose dependencies or retired definitions. Writes and newly replayed transitions still load the lifetime definition tables. A long log can need every locator page.

### Cost of named layouts

After replacing byte offsets and decision codes with [named fields](replay-index.md#reading-an-event), all six commands above read the same numbers of bytes. The two paged readers produced identical index files. Three new alternating pairs of the single-pass reader (`ed6b50c`) and the named-layout build measured median cached verification times of 729.43 ms and 5.58 ms on the million-event store. Median peak memory was 37.06 and 16.81 MiB.

To isolate the layout change, a separate 65,537-event packed history compared the paged reader (`a6861a3`) with the named-layout build. After creating both indexes, three alternating pairs of `verify-history --full` took medians of 3.954 and 4.036 seconds. Both still replayed every event. The current compiler constructs layout records at runtime. This small timing difference is worth checking again when the compiler can resolve the fields at compile time.
