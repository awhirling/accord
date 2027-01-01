# Accord · A planner in revision history

Worked cases for the [native repository](repository.md). The [fixture](fixtures/repository/records.txt) gives the exact objects for four local checkpoints and one alternative layout. Each line is a separate object including its LF. Names such as `G0` and `R0` are shorthand here. All references in the fixture use full keys.

## One project

| Path | Contents at the start |
|---|---|
| `assets/probe.bin` | Four bytes in hex, `00 ff 0d 0a`. Plain mode. |
| `guide.txt` | `A write may fill the buffer.` followed by LF. Plain mode. |
| `src/plan.apace` | The [base planner](https://github.com/awhirling/apace/blob/main/verification/fixtures/base.apace) in canonical layout, with `plan_write` followed by `advance`. |

The two functions have eight part references and share one contract. We need seven distinct parts for the starting project. The eighth object in the fixture is the replacement body from [edit A](https://github.com/awhirling/apace/blob/main/docs/graph-examples.md#two-edits-against-the-same-snapshot).

| Fixture lines | Objects in order |
|---|---|
| 1–4 | Caller label, export, shared contract and original body |
| 5–8 | Helper label, private export, helper body and replacement caller body |
| 9–11 | Original caller, helper and revised caller |
| 12–13 | Graphs `G0` and `G1` |
| 14–16 | File maps `F0`, `F2` and `Fp` |
| 17–20 | Snapshots `S0`, `S1`, `S2` and `Sp` |
| 21–24 | Checkpoints `R0` through `R3` |

The raw guide, probe, source layout and checkpoint notes are separate byte strings. The [fixture driver](fixtures/repository/check.draft) constructs them directly. The project ID ends in `01`. The authors end in `02` and `03`, and the fresh event IDs end in `10` through `13`. All preceding digits are zero for this example.

## Four checkpoints

Each note below ends in one LF. The last column shows the first twelve digest digits for orientation.

| Revision | Parent | Action | Snapshot | Graph | Files | Note | Revision digest |
|---|---|---|---|---|---|---|---|
| R0 | none | start | S0 | G0 | F0 | Start the planner. | `2ff3b88397ea` |
| R1 | R0 | edit | S1 | G1 | F0 | Remove the redundant guard. | `c05d7f240228` |
| R2 | R1 | edit | S2 | G1 | F2 | Change one probe byte. | `537fbbfde9c3` |
| R3 | R2 | restore R0 | S0 | G0 | F0 | Restore the starting project. | `6edbc9963cf1` |

**R0 → R1.** Author `03` removes the caller's guard. The [new program](https://github.com/awhirling/apace/blob/main/verification/fixtures/a.apace) is 644 bytes, down from 681. Report exactly one changed part, `plan_write.body`, and one changed path, `src/plan.apace`. Both snapshots point to `F0`. Following its member IDs through the two graphs reveals the file change. Only the body, caller definition, graph and snapshot are new project objects. The checkpoint adds a note and a revision.

**R1 → R2.** Author `02` replaces `ff` with `fe` in the probe. Report one file change and zero changed definitions. The file length stays four. The guide, program and graph are identical. Any check that actually read the probe must reconsider that input.

**R2 → R3.** Author `02` selects the whole project from `R0`. Compare against `R2` and report the body change and both affected paths. Reuse `S0` directly. Only the note and revision are new. Opening `R1` must still recover the revised caller and original probe. Opening `R2` must still recover the revised caller and changed probe.

**R0 → R3.** Report no project changes. Walking the parents from `R3` visits `R2`, `R1` and `R0`, in that order. An outstanding operation conditioned on head `R0` fails that condition at `R3`, even though both select `S0`. Reconsider the proposal against the current head before trying to publish it.

## A different layout

Change just the header's LF to CR LF in the original source. The result has 682 bytes. Its canonical program still has 681. Keep `G0` and select the verbatim bytes via `Fp` to form `Sp`. Compare `S0` with `Sp` and report a layout change at one path and no program edits.

The existing authoring tool correctly rejects a task issued against the 681-byte file when focusing the 682-byte file. A repository can retain both views. Resolve the submitted edit in its original view, then apply only the allowed part to the current view. Preserve the header's CR LF. Pairing `G1` with the old verbatim layout in `Fp` must fail because those bytes still contain the original body.

## Replay the records

After [building Accord](../readme.md#build), run from the repository root.

```text
.build/build --test repository
```

The driver reconstructs both programs from parts, rebuilds every reference in a temporary object store and checks the two final keys. In a second empty store it captures S0, S1, S2 and Sp with [the snapshot commands](snapshots.md), checks their exact keys and deletes the working files. It recovers each tree and compares both the original bytes and the canonical program. It checks the [comparison reports](snapshots.md#comparison) for the body edit, probe change, restore and alternative layout. A deliberately mismatched G1 and Fp must fail before checkout or comparison.

The driver then [publishes checkpoints](checkpoints.md) R0 through R3, checking each revision against the exact fixture bytes. Retrying R2 must return R2 and identify R3 as current. An edit still based on R0 must fail.

To also reproduce edit A under an issued task and check the stale focus, set `APACE_ROOT` to an Apace checkout with [apace-author](https://github.com/awhirling/apace/blob/main/apps/author/readme.md) built with `issue` and `propose` support. These examples make no behavioral claim.

## Recovery scenarios

The record fixture checks the encoding. The table gives expected outcomes for this project. The [history](../tests/history.draft) and [interruption](../tests/recovery.draft) suites use smaller, disposable local projects to test concurrent changes, offline recovery and process interruption. Accepted history remains a design.

| Exercise | Required observation |
|---|---|
| Disconnect, discard verification markers and remove the original working files | Recover all four projects from the retained objects and catalog. Compare every byte and mode. |
| Interrupt publication of R2 after each object write and at the catalog commit | Recover R1 with no R2 receipt or R2 with its receipt. No reader sees a partial project. |
| Lose R2's reply, publish R3, then retry the original R2 request | Return the R2 receipt and identify R3 as current. Reusing the event with a changed probe fails. |
| Prepare two edits against R1 | Only one can advance R1 directly. Reconsider the other against its successor. |
| Change one byte of the stored original probe without changing its length | Detect the mismatch when reading S0 or S1. Never substitute the newer probe or reset the head. |
| Duplicate a source member, omit the helper, mix G1 with Fp or add a file at `assets` | Reject the snapshot before publication. |
| Submit R3 as an accepted revision | Refuse. It has a checkpoint note and no decision covering a restore against the accepted head. |
