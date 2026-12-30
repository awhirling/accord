# Accord · Repository design

Design for local version control. [Snapshot commands](snapshots.md) implement storage, reconstruction and comparison. [Local checkpoints](checkpoints.md) retain the revision chain and event receipts. The [worked history](repository-examples.md) follows the write planner, a guide and a binary asset through an edit and a restore.

**A task needs to recover the project it started from, even after other people have changed it.** Keep the contents and the events that selected them separately. Restoring Monday's project on Friday yields Monday's bytes and a new entry in Friday's history. A proposal prepared against Monday's head must still notice the intervening work.

Start with one local project, immutable objects and a single sequence of published revisions per history. Readers can hold different revisions and agents can prepare candidates concurrently. Writers coordinate when advancing the head. Accord owns the records and can read them offline. Git can carry this checkout during bootstrap. No repository operation requires Git, a remote service or a branch per task.

## Which identity to use

| Question | Compare |
|---|---|
| Is this still the function I meant to edit? | Its stable [definition ID](https://github.com/awhirling/apace/blob/main/docs/graph.md#what-gets-an-identity). |
| Did its body change? | The body object selected for that ID. |
| Did any part of this definition change? | Its definition revision, the ordered tuple of its parts and kind. |
| Would the compiler read the same standalone program? | The graph, with the same language profile. |
| Would I recover the same tracked project? | The project snapshot, including ordinary files and source presentation. |
| Has anyone advanced this history since my check? | The project, history and exact head revision. |
| Did my interrupted save take effect? | The receipt for my operation in that history. |

Generate a fresh opaque [128-bit ID](https://github.com/awhirling/apace/blob/main/docs/graph.md#what-gets-an-identity) for a project. Keep it across copies of that project's history. A new project can start from identical contents with its own identity. Keep project, definition, author and event IDs in distinct roles. An author's ID records attribution. Establish who acted and what they were allowed to do separately.

### Object keys

Use the [existing object convention](https://github.com/awhirling/apace/blob/main/docs/apb.md#apb-0-on-disk). An object is one immutable byte string. Its key is the byte length and [SHA-256 digest](https://github.com/awhirling/apace/blob/main/docs/packages.md#what-identifies-the-bytes) of exactly those bytes. Each occurrence of `Key` below expands to **two atoms**. The expected role travels with each reference. A reader expecting a body must obtain and parse one body, even if the same key also denotes a file in the project.

```text
Key    = U32 Digest
Digest = h followed by 64 lowercase hexadecimal digits
Id     = @ followed by 32 lowercase hexadecimal digits
```

For example, the empty file has key `0 he3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`. Its presence differs from an absent path. Use full keys for all decisions. A short display prefix is meaningful only with an unambiguous binding in the current view.

1. Capture a bounded immutable input. Compute the key over the bytes a reader will recover. Compression, packing, local paths and temporary names stay outside the key.
2. On a duplicate key, check the existing object and compare both byte strings before sharing storage. On disagreement, stop and isolate the discrepancy. Never replace an existing object in place.
3. Check the expected length, digest, role, format version and required links before relying on an object. A verified immutable copy can be held across reads. A missing object must be recoverable by its full key or reported as missing.
4. Enforce access separately. Sharing bytes between two references confers no permission to discover, edit, publish or run their subjects.

An Apace installer can use the same byte keys. Repository history and installation pins have independent lifetimes. Either owner can still need an object after the other has finished with it.

## Snapshot structure

A project snapshot has two children. The **graph** selects one revision of every definition. The **file map** says where to present those definitions and which other bytes belong to the project. Neither child names its parent.

```text
Snapshot = (snapshot 0 (graph Key) (files Key)) LF
Graph    = (graph 0 (apace 0) { (Id Key) }) LF
Def      = (definition 0 fn (label Key) (export Key) (contract Key) (body Key)) LF
         | (definition 0 type (label Key) (shape Key)) LF
Files    = (files 0 { Entry }) LF
Entry    = (source Path (members { Id }) Layout)
         | (file Path Mode Key)
Layout   = canonical | (verbatim Key)
Mode     = plain | executable
```

Each production ending in `LF` describes the **entire contents of one object**. Braces denote repetition. Use one ASCII line, one space between children, no padding inside parentheses and exactly one final LF. Write unsigned decimal integers without redundant leading zeroes. Check arithmetic before indexing, allocating or expanding. Version 0 limits one object's length to the `u32` range. A reader with tighter storage or work limits reports an incomplete operation. Reject unknown forms, extra fields, duplicates, incorrect ordering and trailing bytes. Raw file contents have no record syntax.

### Definitions and calls

Each field of a definition points to one complete [canonical source part](https://github.com/awhirling/apace/blob/main/docs/graph.md#text-in-git), including its tag and one final LF. The private export `(export)` occupies eight ASCII bytes. Its LF makes nine bytes in storage. Preserve local spellings, ordered arguments, bindings and field order. Expand editing handles before storage. Two functions can share their entire contract object.

Sort graph entries by increasing definition ID. The key in each entry names a `Def`. The mapping supplies the definition's own ID. Two different IDs may select identical definition bytes and remain distinct call targets. Nominal type equality still follows the ID. Reject duplicate IDs and changes of definition kind. Reserve retired IDs in history so a new definition cannot take an old identity.

Store an ordinary `use` with the target's stable ID. Resolve it in the selected graph. This keeps a caller's body key stable across a helper edit and avoids a cycle of object keys even in a future language with recursion. Require well-formed parts, unique identities and resolvable references, including unused bindings, to capture a graph. Check types, behavior and other language obligations separately before acceptance. A body key alone cannot establish the result of a call.

To recover compiler input, emit one `(apace 0)` header with LF. For each entry in graph order, emit the definition kind, ID and part lists in grammar order. Omit each part's storage LF inside the definition. Finish each complete definition with LF. The [build record](https://github.com/awhirling/apace/blob/main/docs/apb.md#what-to-record) continues to identify this canonical stream by its own length and digest. The graph key identifies an index of objects with different bytes.

The first profile stores a standalone program with functions and record types. It also permits an empty graph for a project containing only ordinary files. A repository with several independent programs or [packages](https://github.com/awhirling/apace/blob/main/docs/packages.md#one-root-lock) needs a versioned extension selecting their graphs, membership, manifests, lock and dependency objects. Never flatten independent programs into this mapping or silently omit an unsupported input.

### Ordinary files and source layout

The project supplies an explicit list of managed source paths and ordinary files. Extensions and directory scans cannot select compiler inputs. An example program kept as ordinary data can share IDs with the managed program. Editing that example has no effect on calls.

Capture the supplied set once into private storage. Parse, compare, hash and save from those same immutable inputs. When importing a working directory, require a consistent read of the selected entries or report a conflict and retry. A checkout can keep changing after capture without changing the candidate.

- Encode `Path` as `p` followed by two lowercase hex digits per byte of a nonempty UTF-8 relative path. Sort by the decoded bytes, unsigned, shorter prefix first. Preserve spelling. Use `/` between components. Reject empty components, `.`, `..`, NUL, backslash, absolute and drive-qualified paths. Require unique paths across both entry kinds. A file cannot also be a directory prefix of another path.
- A `file` points to its exact bytes, including any line endings or embedded zeroes. Keep only the executable distinction. Directories are implicit. Exclude links, special files, timestamps, owner, machine permissions and repository storage. A mode never grants execution authority.
- A `source` is a plain file. Its member list gives the declaration order for this file. Across the entire map each graph ID must occur exactly once. Reject missing, repeated or foreign members. The default bytes are one header and the selected definitions in **member order**, using the same printing rules as compiler input.
- Use `canonical` whenever the bytes equal that default. Otherwise `verbatim` holds the exact original bytes. Parse them again under the same rules. Require the same ordered IDs and complete canonical parts as the graph selects. Reject a disagreement or a redundant verbatim copy. The stored presentation can reproduce whitespace but can never override program meaning.

On an ordinary part edit, replace the selected part's span in the current presentation. Preserve unrelated bytes and file membership. Recompute the layout choice and check the round trip. A canonical file usually needs **no file map update**. A formatted file can require a new verbatim object. This costs an extra copy for some edits and gives exact recovery without a second source of binding rules.

Materialize into an empty private destination. Check the destination's path rules and possible aliases, including case and normalization collisions, before writing. Refuse paths the host cannot reproduce safely. Never follow an existing link or overwrite unrelated working files. A failed export leaves the recorded snapshot intact.

### Comparing two snapshots

[`accord diff`](snapshots.md#comparison) returns two views of the same change. Acceptance will separately need to check the consequences for callers and task scope.

1. **Program.** Join by stable ID. Report creation, removal or changed parts with both keys. For equal definition keys skip all part comparisons. Recompute affected checks from the [dependency rules](https://github.com/awhirling/apace/blob/main/docs/verification.md#incremental-checking). An unchanged caller can need a new check.
2. **Files.** Join by exact path. Show added and removed paths, role, mode, membership, layout and materialized byte changes. A move of an ordinary file is a removal and an addition. Matching bytes can suggest a move for display. They grant no write permission at the destination.

For a source path, compare the member revisions as well as its map entry. The same entry can render different bytes under different graphs. Distinguish an authorized part replacement's generated text from an independent change to formatting or placement. A body grant cannot smuggle a second edit into a verbatim file, move a definition or write an asset. File and layout writes need explicit scope. The [Apace task tool](https://github.com/awhirling/apace/blob/main/apps/author/readme.md) has no such grants.

Start with flat ordered maps to make equality and reconstruction easy to check. One changed part can require rewriting map entries but leaves unrelated payloads alone. Measure map bytes read and written as projects grow. Local indexes and storage sharing may accelerate these operations while preserving every logical object key.

## Revision history

The current implementation provides one local checkpoint head per project. The design adds a second head for accepted work. Each starts empty. Select a history by project ID and kind. Agents can pin as many draft snapshots as they need without moving either head.

Each head names a **revision**. Each revision selects one complete snapshot and records how the project got there. A snapshot contains no parent, author, task, approval, timestamp or cache. History can differ even when every tracked byte agrees.

```text
Revision = (revision 0 (project Id) (event Id) (parent Parent)
            (snapshot Key) (author Id) Action Basis) LF
Parent   = none | Key
Action   = (start) | (edit) | (restore Key)
Basis    = (checkpoint Key) | (accepted Key)
```

Wrap only for display. Apply the same canonical object rules. The revision key covers the whole line. The event is a fresh operation ID chosen before the first attempt. Parent order determines history. A date, file modification time or ordering of opaque IDs cannot decide which revision won.

| Action | Required relationship |
|---|---|
| `start` | The history is empty, the parent is `none` and this is its sole root. |
| `edit` | The parent is the exact current head. The new snapshot differs from its parent's. |
| `restore` | The parent is the current head. The additional key names an earlier revision on that same parent chain. Select exactly its snapshot. |

Follow parents to the root when reading history. Require one project, one history kind, unique events, matching keys and no cycles. A restore reference explains the choice of contents. It is never an extra parent. An ordinary edit that happens to reproduce older contents is still an edit. If the requested contents already equal the current snapshot, check scope and conflicts first, then return `unchanged` without appending a revision. Record that outcome against the observed head so a retry cannot apply it later to different contents.

**Checkpoint history** is the first storage exercise. Its basis key names the exact bytes of a local intent note, which can be empty. It makes no claim of successful verification. Allow structurally complete drafts here. An incomplete buffer can remain a private working file. Saving it cannot silently replace a managed source entry with ordinary bytes.

**Accepted history** has its own protected head. Its basis key must name a [change decision](https://github.com/awhirling/apace/blob/main/docs/changes.md#from-focus-to-acceptance) establishing this transition. Require an independently supported decision profile before advancing it. A checkpoint-only implementation must refuse this operation. An accepted root requires the initial checks. A later decision must bind the parent and candidate, even when restoring a previously accepted snapshot. Never promote a checkpoint by relabeling its head.

Retain the issued task and request, original base revision, exact proposal and author, effective policy, any reviews, both compared snapshots, checker and rule versions, results and the evidence needed for replay. A rebased proposal keeps its original base and records the actual parent separately. Bind the decision to the project, event, expected parent, author, action including any restore target, and candidate snapshot **before** the revision exists. The revision then names the decision. The final receipt names the resulting revision. This ordering avoids circular identities.

### Working against a moving head

An agent starts from a pinned base revision `B` and prepares an isolated candidate. The accepted head may advance independently. In the [current authoring tool](https://github.com/awhirling/apace/blob/main/apps/author/readme.md), `s…` identifies one exact input stream and `t…` identifies a task file. Preserve those meanings. A repository assignment must additionally bind the project, history, base revision, selected source view and task version under issuer control. It must be possible to reconstruct the exact focused input. A matching file alone cannot identify that assignment.

For a proposed part replacement, let `H` be the head observed when integration starts. Resolve handles at `B` and validate every attempted write before dropping redundant ones. If the proposed key equals the current part, keep it. If the current key equals the base part, apply the proposal. Otherwise report a conflict, including a missing target. Preserve unrelated parts and files from `H`. Apply the [additional rules](https://github.com/awhirling/apace/blob/main/docs/changes.md#concurrent-edits) for changes with authorized differences.

Construct the full candidate `C` and verify **against H**, including every new caller. A successful comparison with `B` cannot settle that question. If the head changes again before commit, repeat from resolution. The agent needs a new decision from a person only when the [existing authorization](https://github.com/awhirling/apace/blob/main/docs/changes.md#which-decisions-carry-forward) no longer covers the result.

### Restore and retention

Reading an older revision requires no history change. Restoring it proposes a new transition. Compare the whole requested snapshot against today's head, including files, removed definitions and protected boundaries. Check present authority and retired identities. A checkpoint restore can recover a deleted definition under its original ID from that exact ancestor. Never give the ID to a different definition. Accepted history still enforces [retired interface reservations](https://github.com/awhirling/apace/blob/main/docs/changes.md#interface-evolution). If policy forbids reinstating an old binding, refuse the restore and leave the historical bytes readable. Restoring project contents does not restore old permissions, reset receipts, deploy a release or roll back a running service.

Keep every published revision, its ancestors, snapshots and all required objects reachable offline. Retain task bases, saved drafts and replay material under explicit pins. Readers hold immutable inputs through their operation. Treat indexes, source spans, reverse edges and cached proofs as disposable. The first version keeps all history and performs no automatic collection.

## Publishing one revision

Accord implements local storage, locking and [catalog publication](checkpoints.md#storage-and-recovery) in Apace. The [Apace process target](https://github.com/awhirling/apace/blob/main/compiler/process/readme.md) provides access to the operating system. Publication requires a trusted local filesystem that supports the necessary locking, renames and synchronization. The design extends these rules to accepted revisions.

1. Look up the event in this history before checking for a stale parent. Bind it to the caller and complete request, including the expected parent. After a lost reply, an identical retry returns the original receipt with the current head reported separately. A different request reusing that event is a conflict. Use a fresh event for a newly prepared transition.
2. Read and hold the expected head. Stage and verify new objects, including any proposed revision, outside the commit. Require the entire referenced set to be available. Refuse incomplete captures, exceeded limits and storage failures.
3. Serialize the final decision with other writers. Repeat the event lookup, then match the project, history kind, exact expected head revision and current authority. Recheck mutable prerequisites of an accepted decision. Two writers prepared on the same parent cannot both publish directly on it.
4. Make the bytes durable before exposing their keys. Commit the head, retention obligations, event binding and receipt together. An `unchanged` result requires the same head check and records a receipt without moving the head. Acknowledge success only after that commit is durable. Existing readers can finish on the old revision.

After interruption, recover the old complete state or the new complete state. Objects left in staging cannot elect a head. If the committed catalog is uncertain, stop writes. If a retained object is damaged, report the affected role and key, block dependent reads and repair from matching bytes. Never silently move the head to the latest readable ancestor. Detecting rollback of the entire trusted store would require an independent observation.

## First implementation boundary

The [immutable object store](objects.md) holds the [planner vectors](repository-examples.md). Accord constructs, reconstructs and compares snapshots by key. The [local checkpoint implementation](checkpoints.md) covers offline restore, retries and interrupted publication. Accepted work still needs a protected decision path and independent checks before automatic integration. Synchronization, distributed histories, storage compaction and optional Git interchange can follow independently. No existing checkout needs to migrate to exercise these rules.
