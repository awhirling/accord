# Accord · Project snapshots

A snapshot key identifies the [graph and file map](repository.md#snapshot-structure) together. Copy the complete object directory and keep the full key to recover the snapshot in a different location. The original project, a compiler and Git are unnecessary for recovery. Start with the [command example](../readme.md#save-and-recover-a-project).

## Selecting files

Supply an existing store and project root. Each `--source` or `--file` selects one regular file by relative path. Order on the command line has no effect. An empty selection gives an empty project.

- **Managed sources** belong to a single Apace 0 program. Each file begins with its own `(apace 0)` header and contains complete function or record definitions with permanent IDs. Bindings may point across files. All selected sources must be plain files.
- **Ordinary files** keep every byte and the distinction between plain and executable. An example program can be ordinary data even if its IDs repeat those of the managed program. Empty files are preserved. Directories are implicit.
- Use UTF-8 names, forward slashes and exact spelling. Absolute paths, drive prefixes, backslashes, empty components, `.`, `..`, symbolic links, multiply linked files, special files and paths inside the object directory are rejected. Choose trusted root and destination parent directories. Accord needs access to inspect their ancestors to check that the trees stay outside the store's object directory.

If capture fails, read the diagnostic on standard error. For example, a missing header, a broken declaration or a second definition with the same ID can point to a specific file, even if several sources follow it. A missing binding can involve more than one file. Check the selection as well as the call. Accord omits names containing quotes or ASCII control characters from these messages.

Accord checks the selection and sizes before saving any files. It reads each selected file into a buffer, checks its identity, size, mode and change time around the read and rechecks the selected names after the last read. A detected change aborts the operation. These checks rely on filesystem metadata. If another program is actively replacing files, capture a stable project view first.

Accord saves ordinary file contents as [objects](objects.md) and keeps only their keys in the project buffer. This lets a project hold several large files while leaving room for the source text.

The graph stores each part separately. A canonical source file needs only its ordered list of members in the file map. For any other layout Accord also stores the original bytes. Moving a definition or changing just one line ending can change the project key while leaving the graph key unchanged. The root object is saved last. If capture fails, complete objects can remain in the store without a published snapshot key.

Managed sources can use [quoted byte arrays](https://github.com/awhirling/apace/blob/main/apps/author/readme.md#prepare-a-short-byte-array) such as `(bytes 6 "Hi\n")`. Accord expands the literal when building the graph. Switching to the equivalent `fill` and `put` expression changes only the file layout and bytes. `checkout` restores the exact text you saved and `program` emits the expanded expression.

## Recovery

`verify-snapshot`, `program`, `files`, `read` and `checkout` all walk the complete set of references, including ordinary files. A missing or damaged object blocks recovery. A valid digest alone cannot establish that an object is a function body or that a particular layout belongs to the selected graph.

The reader checks record forms and ordering, follows each part reference and places every definition in exactly one source file. It parses the recovered presentations together and compares their ordered IDs and canonical parts with the graph. This also catches a verbatim file containing an older implementation.

- `program` emits one header followed by definitions sorted by ID. An ordinary-file-only project produces just the header. Structural validation covers the source envelopes, parts and bindings. Type checking, compilation and behavioral verification are separate.
- `./accord files STORE SNAPSHOT` prints a JSON array sorted by the UTF-8 bytes of each relative path. Each entry has a `path`, a `role` of `source` or `file`, and an `executable` boolean. An empty snapshot prints `[]`. Use the decoded path with `read` or `replace`.
- `./accord read STORE SNAPSHOT PATH` writes one file to standard output after verifying the snapshot. Use the exact stored path, such as `src/main.apace`. You get the original source text or binary contents with no extra newline. This command does not create a directory or apply executable permissions.
- `checkout` requires a new destination with an existing parent. It creates a private sibling directory, checks for spelling collisions as it creates entries and writes plain files with mode 0600, executable files with mode 0700 and directories with mode 0700. For each ordinary file it verifies the bytes again before writing them to the staging directory. It publishes the completed directory with an exclusive rename. An existing path wins any race. On failure Accord attempts to clean up the staged files. A killed process can leave a hidden staging directory.

A checkout never runs the recovered files, selects a history head or grants an approval. Treat a lost reply as uncertain and inspect the destination before retrying.

## Replace one file

Use `replace` to prepare a candidate from an existing snapshot. It prints the new snapshot key and leaves the working tree and project history alone. For example, to change a guide in the snapshot from the [getting started example](../readme.md#save-and-recover-a-project), run the following.

```sh
./accord read "$store" "$snapshot" readme.md > "$store/draft"
printf '\nNew section\n' >> "$store/draft"
candidate=$(./accord replace "$store" "$snapshot" readme.md "$store/draft")
./accord diff "$store" "$snapshot" "$candidate"
```

The path must match an existing file exactly. Supply a regular file, omit the last argument or use `-` to read standard input. Accord keeps the path, role and executable mode from the snapshot. The replacement file's name and permissions have no effect. Identical bytes give the original snapshot key.

Accord checks the original snapshot before reading the replacement. It checks the project limits and parses all managed sources together. An edit that breaks a binding cannot produce a snapshot. Compile and verify the candidate separately before [saving a checkpoint](checkpoints.md).

## Apply a program across source files

An Apace tool can work with one complete program even when the project splits it across files. Export the program with `accord program` and prepare a draft with the same definition IDs and kinds. To put the edited parts back into their original files, run the following with `apace-author` on your path.

```sh
set -eu
apace-author canon draft.apace > "$store/edited"
candidate=$(./accord apply-program "$store" "$snapshot" "$store/edited")
./accord diff "$store" "$snapshot" "$candidate"
```

`apply-program` accepts canonical input from a file or standard input. Use `-` or omit the final argument for standard input. Each changed label, export, contract, body or record shape replaces just that part, in canonical form. All text outside those parts stays byte-for-byte the same, including spacing, quoted bytes, definition order and source file boundaries. Ordinary files keep their bytes and modes. An unchanged program returns the original key.

The [implementation](../src/rewrite.apace) checks IDs and kinds, rebuilds the candidate and compares the exported program to the entire input before returning a key. It never advances a checkpoint. As with `snapshot`, structural checks do not establish types or behavior. For a new definition, a removal or a move, use `snapshot` to specify the intended file layout.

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
| Selected files and definitions | 1,024 files and 1,024 definitions |
| Project-relative path and component | 4,095 and 255 UTF-8 bytes, subject to filesystem and command line limits |
| Ordinary file or standalone object | 16 MiB each |
| Selected file contents, including managed sources | 64 MiB in total, counting each path even when contents repeat |
| Combined managed source | 1 MiB before and after expanding byte literals, including one separator byte per source file |
| Canonical program, file map, graph or individual source part | 1 MiB each |
| Combined path bytes, ordinary file keys and original source bytes | 2,076,668 bytes |
| Graph reader | 262,132 tokens counting atoms, parentheses and separators between source files, 256 nested lists, 128 bytes per atom and 256 bindings per body |

All limits apply together. A project of small files with long names can fill its file map before reaching the file count limit. The [large file test](../tests/assets.sh) checks the exact file and project limits and rejects a stored map that exceeds the total.

## Implementation

- [Path handling](../src/paths.apace) captures the selected files and stages checkouts. It inserts path indexes in byte order using binary search, then searches for each name followed by a slash. A file and a descendant can be separated by other names in that order, as in `a`, `a-`, `a/b`. [graph.apace](../graph.apace) reads the managed sources together and checks headers, definitions, binding targets and call aliases across the full set.
- [Construction](../src/construct.apace) turns graph parts and file entries into records. [Recovery](../src/recover.apace) follows their keys, reassembles the program and checks the recovered project.
- [Comparison](../src/diff.apace) prepares verified indexes, [compare.apace](../compare.apace) merges them and [reporting](../src/diff-report.apace) emits text or JSON.

The [planner fixtures](repository-examples.md#replay-the-records) check the published keys and expected changes. The [byte literal tests](../tests/bytes.sh) cover layout changes, exact recovery and invalid input. The [snapshot](../tests/snapshots.sh) and [comparison](../tests/comparison.sh) tests also split a [record and two functions](../tests/flip.apace) across files, adapted from [Apace's authoring example](https://github.com/awhirling/apace/blob/main/apps/author/tests/flip.draft).
