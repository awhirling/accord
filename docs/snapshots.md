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

The [planner fixtures](repository-examples.md#replay-the-records) check the published keys. The [snapshot tests](../tests/snapshots.sh) also split a [record and two functions](../tests/flip.apace) across files, adapted from [Apace's authoring example](https://github.com/awhirling/apace/blob/main/apps/author/tests/flip.draft).
