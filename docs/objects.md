# Accord · Immutable objects

An object is the exact sequence of bytes a successful read returns. Empty input, embedded zeroes and trailing line endings are ordinary data. A key consists of the decimal byte count, one space, `h` and the 64 lowercase hexadecimal digits of the SHA-256 digest. The CLI prints one LF after the key. That LF is outside the key.

For example, `printf abc | ./accord key` prints

```text
3 hba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

The [repository format](repository.md#object-keys) allows a 32-bit byte count. This implementation holds one complete input at a time, capped at 16 MiB. An extra byte detects overflow even on pipes. An object may later serve several roles. The consumer of a reference must still validate its expected record and links.

## Who handles each step

[store.apace](../store.apace) runs under compiler B's bounded stream interface. The [host adapter](../host.c) invokes it with one operation byte, one unsigned byte giving the key length, the key without a terminator and the raw payload. The maximum input is 2 + 74 + 16,777,216 bytes. Single-object operations return the full key. Discard any response on a failed exit.

| Operation | Inputs | Apace decision |
|---|---|---|
| `K` | No key, captured payload | Compute the canonical key for this payload. |
| `L` | Requested key, no payload | Accept only canonical keys within capacity before opening a file. |
| `V` | Requested key and captured payload | Recompute the key and require an exact match before releasing bytes. |
| `B` | No outer key, one to 4,096 framed objects | Verify every key in order. Return one byte of value 1 only on complete success. |

Each batch entry contains a four-byte big-endian content length, one key-length byte, the full key and the exact contents. The whole batch payload fits in 16 MiB. A single object too large for the framing uses `V`. [Incremental history verification](checkpoints.md#incremental-verification) falls back to individual reads on a batch mismatch so the diagnostic identifies the affected role and key.

The digest uses checked unsigned words. `plus` implements addition modulo 2³² by testing the available headroom before adding. `padded` supplies the final bit, zeroes and bit length as the schedule reads each block. The top four length bytes are always zero within this capacity. Only the bytes following the request header and key enter the digest.

## Publication

Use a trusted local store directory with ordinary filesystem semantics for private files, hard links and directory synchronization. Accord opens `objects` relative to that directory and requires it to belong to the current user with no group or other access. Its final object names are full keys. Hidden staging names cannot pass key validation.

1. Capture input once. Compute its key from that buffer and keep it for publication. A caller importing changing files must supply a consistent view of the intended contents.
2. Create a private staging file exclusively in the object directory. Write the full buffer, make the file read-only, synchronize it and close it.
3. Create the final name with a hard link. This operation cannot replace an existing entry. If another writer won, open that entry without following links, require a regular file and compare its full length and bytes against the keyed buffer. Equality verifies the existing bytes. On disagreement, fail and leave the existing entry untouched.
4. Remove the staging name and synchronize the directory before returning the key. A failed final sync or lost reply may leave a complete object visible. Retrying with identical bytes is safe.

A killed writer can leave a staging file. Accord ignores those names. A read opens the requested object once and verifies the same buffer it will return. Damage blocks that read. A write never repairs damaged bytes in place. Read-only modes help prevent accidental edits, but the local account controls the store and can remove its files. Keep independent backups.

Publication here covers one object. The [checkpoint catalog](checkpoints.md#storage-and-recovery) publishes the head and receipt together after these objects are durable. Include the hidden checkpoint directories when copying the store.

## Checks

Run `./tests/run.sh` from the checkout. The [suite](../tests/run.sh) checks digest vectors against the host's `sha256sum` or `shasum`, binary round trips, competing writers, damaged objects, invalid names, size limits and an interrupted staging write. The [planner fixture](repository-examples.md#replay-the-records) exercises the same store with known keys for parts, definitions, file maps, snapshots and revisions.
