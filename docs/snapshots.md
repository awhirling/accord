# Accord · Project snapshots

A snapshot key identifies the [graph and file map](repository.md#snapshot-structure) together. Copy the complete object directory and keep the full key to recover the snapshot in a different location. The original project, a compiler and Git are unnecessary for recovery. Start with the [command example](../readme.md#save-and-recover-a-project).

## Selecting files

Supply an existing store and project root. Each `--source` or `--file` selects one regular file by relative path. Order on the command line has no effect. An empty selection gives an empty project.

- **Managed sources** belong to a single Apace 0 program. Each file begins with its own `(apace 0)` header and contains complete function or record definitions with permanent IDs. Bindings may point across files. All selected sources must be plain files.
- **Ordinary files** keep every byte and the distinction between plain and executable. An example program can be ordinary data even if its IDs repeat those of the managed program. Empty files are preserved. Directories are implicit.
- Use UTF-8 names, forward slashes and exact spelling. Absolute paths, drive prefixes, backslashes, empty components, `.`, `..`, links, special files and paths inside the object directory are rejected. Choose trusted root and destination parent directories.

Accord reads each input into memory once. It checks file identity, size, mode and change time around the read and rechecks the selected names after the last read. A detected change aborts the operation. These checks rely on host metadata. If another program is actively replacing files, capture a stable project view first.

The graph stores each part separately. A canonical source file needs only its ordered list of members in the file map. For any other layout Accord also stores the original bytes. Moving a definition or changing just one line ending can change the project key while leaving the graph key unchanged. The root object is saved last. If capture fails, complete objects can remain in the store without a published snapshot key.

## Recovery

`verify-snapshot`, `program` and `checkout` all walk the complete set of references, including ordinary files. A missing or damaged object blocks recovery. A valid digest alone cannot establish that an object is a function body or that a particular layout belongs to the selected graph.

The reader checks record forms and ordering, follows each part reference and places every definition in exactly one source file. It parses the recovered presentations together and compares their ordered IDs and canonical parts with the graph. This also catches a verbatim file containing an older implementation.

- `program` emits one header followed by definitions sorted by ID. An ordinary-file-only project produces just the header. Structural validation covers the source envelopes, parts and bindings. Type checking, compilation and behavioral verification are separate.
- `checkout` requires a new destination with an existing parent. It creates a private sibling directory, checks for spelling collisions as it creates entries and writes plain files with mode 0600, executable files with mode 0700 and directories with mode 0700. It publishes the directory with an exclusive rename. An existing path wins any race. Ordinary failures remove the attempted files. A killed process can leave a hidden staging directory.

A checkout never runs the recovered files, selects a history head or grants an approval. Treat a lost reply as uncertain and inspect the destination before retrying.

## Comparison

`./accord diff STORE 'BEFORE' 'AFTER'` verifies the complete snapshots before printing anything. It works offline with only the object store and the two keys. Identical keys still require a valid snapshot. A successful comparison exits with status zero, including when it finds changes. An invalid input fails with a diagnostic and no report.

For example, removing the guard from the [planner](repository-examples.md#four-checkpoints) produces two lines.

```text
~ fn plan_write.body @027378efb0544b6e8ab934f4ae56f098
~ source "src/plan.apace" bytes
```

`+` means added, `-` removed and `~` edited. Unchanged entries are omitted. An empty report means both snapshots describe the same project.

- **Definitions** appear in ID order. Matching IDs retain their identity through renames and moves. A function can change its label, export, contract or body. A record can change its label or shape. Changing the kind of an existing ID fails.
- **Files** appear in path byte order. A move removes one path and adds another. `role` distinguishes managed sources from ordinary files. `mode` distinguishes plain and executable files. `members` covers both membership and declaration order. `bytes` compares the exact contents a checkout would write, even if both snapshots share one file map.
- **Layout** identifies formatting changes outside replaced parts. When source members match in order, Accord skips only the spans whose canonical part keys changed. It compares everything else, including line endings and whitespace inside unchanged parts. Formatting entirely inside a replacement can switch a file between canonical and verbatim storage without a separate `layout` flag. If membership changes and either side has verbatim layout, Accord conservatively reports layout too.

### JSON output

Append `--json` for one object with the two snapshot keys in `before` and `after` and two ordered arrays, `definitions` and `files`. An unchanged project has two empty arrays. Each entry has a `change` of `add`, `remove` or `edit`. The missing side of an addition or removal is `null`.

- Definition entries have `id`, `kind` and a `before` and `after` with the label and definition key. For edits, `parts` maps each changed part name to its old and new keys. Additions and removals describe the whole definition and leave `parts` empty.
- File entries have `path` and a `before` and `after` with role, mode and the key of the exact file contents. Each source side also includes `layout` and ordered `members`. The `changes` array lists the flags for edits and is empty for whole-file additions and removals. Accord computes canonical source keys in memory. The corresponding file bytes may have no separate object in the store.

Comparison describes direct changes. It grants no write permission and does not check dependent callers or prove behavior.

## Implementation limits

| Resource | Limit |
|---|---|
| Selected paths and definitions | 1,024 each |
| Path and component | 4,095 and 255 UTF-8 bytes, subject to host limits |
| One object | 16 MiB |
| Total tracked file contents | 64 MiB |
| Combined managed source | 1 MiB including one separator byte per file |
| Reader | About 131,000 tokens, 256 nested lists, 128 bytes per atom and 256 bindings per body |

[graph.apace](../graph.apace) reads the held managed sources separated by zero bytes. It checks headers, definitions, binding targets and call aliases across the full set. It emits the header and each definition's head, canonical parts and closing parenthesis on separate lines. [snapshot.c](../snapshot.c) encodes and reads the versioned records, maps IDs to their parts and matches that projection on recovery. [files.c](../files.c) handles capture and checkout. Both paths use the [immutable object store](objects.md).

[compare.apace](../compare.apace) merges ordered definition and path indexes and classifies changes. [compare.c](../compare.c) supplies the verified inputs and renders the report. The [planner fixtures](repository-examples.md#replay-the-records) check the published keys and expected changes. The [snapshot](../tests/snapshots.sh) and [comparison](../tests/comparison.sh) tests also split a [record and two functions](../tests/flip.apace) across files, adapted from [Apace's authoring example](https://github.com/awhirling/apace/blob/main/apps/author/tests/flip.draft).
