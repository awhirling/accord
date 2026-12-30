# Accord

Accord is a local version control system under development for [Apace](https://github.com/awhirling/apace) projects. The goal is for people and agents to work from independent snapshots and combine verified changes without managing branches by hand.

**The immutable object store works today.** It saves exact bytes, gives identical content the same key, and checks an object before returning it. Snapshots, revision history and verified acceptance are still [designs](docs/repository.md).

## Build

Use a native Apace compiler B for [Apple silicon](https://github.com/awhirling/apace/blob/main/compiler/macos/readme.md#rebuild-from-linux-b2) or [Linux x86-64](https://github.com/awhirling/apace/blob/main/compiler/readme.md#rebuild-from-source). The filesystem adapter needs a C11 compiler. On macOS, install Apple's command line tools. The build writes to `.build`. Running Accord needs no Git, compiler, network or Apace checkout.

If you already built `apace-author` in a sibling Apace checkout, use its copy of compiler B.

```sh
./build.sh ../apace/apps/author/.build/compiler
./tests/run.sh
```

Otherwise pass the path to your native compiler directly to `./build.sh`.

## Store and recover a file

```sh
set -eu
store=$(mktemp -d)
key=$(./accord put "$store" store.apace)
./accord verify "$store" "$key"
./accord get "$store" "$key" > "$store/recovered.apace"
cmp store.apace "$store/recovered.apace"
```

Keep the full key, including the space. Quote it as one argument. Save recovered files to a fresh path, since a shell redirect truncates an existing file before Accord runs.

| Command | Result |
|---|---|
| `./accord key [FILE]` | Print the key without saving anything. |
| `./accord put STORE [FILE]` | Save the bytes and print the key. An identical write returns the same key. |
| `./accord get STORE 'KEY'` | Write the verified bytes to standard output. |
| `./accord verify STORE 'KEY'` | Check the stored bytes and print the key on success. |

Use a regular file, or omit `FILE` or pass `-` to read standard input. The first build accepts up to **16 MiB per object**. Choose an existing local directory for `STORE`. The first write creates its private `objects` directory. A failed lookup or verification exits unsuccessfully and returns no object bytes.

## Development

- [Object storage](docs/objects.md) describes identity, the host interface and failure handling.
- [Repository design](docs/repository.md) describes how definitions, files and history fit together.
- [Planner example](docs/repository-examples.md) follows a body edit, a binary asset change and a restore through four checkpoints.

The planner examples are adapted from [Apace's write planner](https://github.com/awhirling/apace/blob/main/docs/graph-examples.md). [License](license.md)
