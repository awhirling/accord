// A disposable verifier-owned prefix index. Never import decisions from a
// project or store. Only the local build writes this directory. The store
// supplies the authoritative catalog and every byte checked on a hit.
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE
#include "verification.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef ACCORD_PROFILE
#define ACCORD_PROFILE ""
#endif

typedef struct {
    Key profile;
    unsigned char version;
    uint32_t events, identities, dependencies;
} Header;

static const char *executable;

void verification_init(const char *host) {
    executable = host;
}

static int private_file(int fd, int directory) {
    struct stat st;
    return !fstat(fd, &st) && st.st_uid == geteuid() && !(st.st_mode & 077) &&
           (directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode));
}

void verification_open(Verification *v, int dir, const char *project) {
    *v = (Verification){.fd = -1};
    if (dir < 0 || !*ACCORD_PROFILE) return;
    const char *slash = strrchr(executable, '/');
    if (!slash || strcmp(slash, "/host")) return;
    char path[PATH_LIMIT + 1];
    size_t prefix = (size_t)(slash - executable);
    if (prefix + sizeof "/verified" > sizeof path) return;
    memcpy(path, executable, prefix);
    strcpy(path + prefix, "/verified");
    struct stat st;
    if (fstat(dir, &st)) return;
    int flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW;
    int fd = open(path, flags);
    if (fd < 0 && errno == ENOENT && (!mkdir(path, 0700) || errno == EEXIST))
        fd = open(path, flags);
    if (fd < 0) return;
    if (!private_file(fd, 1)) { close(fd); return; }
    v->fd = fd;
    snprintf(v->name, sizeof v->name, "%s-%llx-%llx", project,
             (unsigned long long)st.st_dev, (unsigned long long)st.st_ino);
}

void verification_close(Verification *v) {
    if (v->fd >= 0) close(v->fd);
    free(v->refs);
    *v = (Verification){.fd = -1};
}

static int compare_keys(const void *a, const void *b) { return strcmp(a, b); }

static void compact(Verification *v) {
    qsort(v->refs, v->count, sizeof(Key), compare_keys);
    size_t refs = 0;
    for (size_t i = 0; i < v->count; i++) {
        if (refs && !strcmp(v->refs[i], v->refs[refs - 1])) continue;
        if (refs != i) memcpy(v->refs[refs], v->refs[i], sizeof(Key));
        refs++;
    }
    v->count = refs;
}

void verification_track(Verification *v, const char *key) {
    if (v->fd < 0) return;
    if (v->count == MAX_BYTES / sizeof(Key)) {
        compact(v);
        if (v->count == v->capacity) { verification_close(v); return; }
    }
    if (v->count == v->capacity) {
        size_t cap = v->capacity ? v->capacity * 2 : 128;
        if (cap > MAX_BYTES / sizeof(Key)) cap = MAX_BYTES / sizeof(Key);
        Key *refs = realloc(v->refs, cap * sizeof(Key));
        if (!refs) { verification_close(v); return; }
        v->refs = refs;
        v->capacity = cap;
    }
    memset(v->refs[v->count], 0, sizeof(Key));
    strcpy(v->refs[v->count++], key);
}

static int transfer(int fd, void *bytes, size_t n, int writing) {
    unsigned char *p = bytes;
    while (n) {
        ssize_t done = writing ? write(fd, p, n) : read(fd, p, n);
        if (done < 0 && errno == EINTR) continue;
        if (done <= 0) return 0;
        p += done;
        n -= (size_t)done;
    }
    return 1;
}

static int exact_read(int fd, void *bytes, size_t n) {
    char extra;
    return transfer(fd, bytes, n, 0) && read(fd, &extra, 1) == 0;
}

// The index never provides a path. Check the bounded key before openat,
// then have store.apace check the entire canonical key against the bytes.
static int payload_size(const char *key, size_t *size) {
    size_t value = 0, i = 0;
    for (; i < 8 && key[i] >= '0' && key[i] <= '9'; i++)
        value = 10 * value + (size_t)(key[i] - '0');
    if (!i || value > MAX_BYTES || (i > 1 && key[0] == '0') ||
        key[i] != ' ' || key[i + 1] != 'h') return 0;
    for (size_t j = 0; j < 64; j++) if (hex_digit(key[i + 2 + j]) < 0) return 0;
    *size = value;
    return key[i + 66] == 0;
}

// Revalidate retained bytes in bounded batches. Invoke the record decoder
// only on those same verified bytes. Any miss falls back to normal replay,
// which supplies the precise role and key if an object is damaged.
static int check_objects(int dir, Key *keys, size_t count, RecordReader reader, void *ctx) {
    if (!count) return 1;
    unsigned char *data = malloc(MAX_BYTES + 1);
    if (!data) return 0;
    size_t offsets[4096], sizes[4096];
    size_t i = 0;
    while (i < count) {
        size_t first = i, used = 0;
        while (i < count && i - first < 4096) {
            const char *key = keys[i];
            size_t size;
            if (!payload_size(key, &size)) goto miss;
            size_t n = strlen(key);
            if (5 + n + size > MAX_BYTES - used) {
                if (used) break;
                // An object can fill the entire 16 MiB worker payload.
                if (reader) goto miss;
                load_object(dir, key, data, "retained object");
                i++;
                first++;
                continue;
            }
            for (int j = 3; j >= 0; j--) data[used++] = (unsigned char)(size >> (8 * j));
            data[used++] = (unsigned char)n;
            memcpy(data + used, key, n);
            used += n;
            int fd = openat(dir, key, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
            if (fd < 0) goto miss;
            struct stat st;
            int ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && exact_read(fd, data + used, size);
            if (close(fd) || !ok) goto miss;
            offsets[i - first] = used;
            sizes[i - first] = size;
            used += size;
            i++;
        }
        if (used && !verify_batch(data, used)) goto miss;
        for (size_t j = first; j < i; j++) {
            const char *bytes = (const char *)data + offsets[j - first];
            if (reader) reader(ctx, keys[j], bytes, sizes[j - first]);
            else retain_object(dir, keys[j], bytes, sizes[j - first]);
        }
    }
    free(data);
    return 1;
miss:
    free(data);
    return 0;
}

static unsigned char *read_index(Verification *v, size_t *length) {
    int fd = openat(v->fd, v->name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return NULL;
    struct stat st;
    Key checksum, actual = {0};
    unsigned char *data = NULL;
    if (private_file(fd, 0) && !fstat(fd, &st) &&
        st.st_size >= (off_t)(sizeof checksum + sizeof(Header)) &&
        st.st_size <= (off_t)(sizeof checksum + MAX_BYTES)) {
        *length = (size_t)st.st_size - sizeof checksum;
        data = malloc(*length);
        if (data && (!transfer(fd, checksum, sizeof checksum, 0) || !exact_read(fd, data, *length))) {
            free(data);
            data = NULL;
        }
    }
    close(fd);
    if (!data) return NULL;
    object_key(data, *length, actual);
    if (memcmp(checksum, actual, sizeof actual)) { free(data); return NULL; }
    return data;
}

size_t verification_resume(Verification *v, int dir, const Catalog *c,
                           Identity **ids, size_t *id_count, RecordReader reader, void *ctx) {
    if (v->fd < 0 || !c->count) return 0;
    size_t length = 0;
    unsigned char *data = read_index(v, &length);
    if (!data) return 0;
    Header header;
    memcpy(&header, data, sizeof header);
    size_t events = header.events, names = header.identities, refs = header.dependencies;
    size_t name_bytes = names * sizeof(Identity);
    Key profile = ACCORD_PROFILE;
    size_t prefix = 0;
    if (header.version != 1 || !events || events > c->count || !refs ||
        memcmp(header.profile, profile, sizeof profile) ||
        sizeof header + name_bytes + (events + refs) * sizeof(Key) != length) goto done;
    Identity *saved = (Identity *)(data + sizeof header);
    Key *keys = (Key *)(data + sizeof header + name_bytes);
    if (memcmp(keys, c->keys, events * sizeof(Key))) goto done;
    for (size_t i = 0; i < names; i++) {
        if (saved[i].id[ID_LEN] || !saved[i].last || saved[i].last > events ||
            (saved[i].kind != 1 && saved[i].kind != 2) ||
            (i && strcmp(saved[i - 1].id, saved[i].id) >= 0)) goto done;
    }
    Key *objects = keys + events;
    if (!check_objects(dir, objects, refs, NULL, NULL) ||
        !check_objects(dir, keys, events, reader, ctx)) goto done;
    if (names) {
        *ids = malloc(name_bytes);
        if (!*ids) goto done;
        memcpy(*ids, saved, name_bytes);
    }
    *id_count = names;
    for (size_t i = 0; i < refs; i++) verification_track(v, objects[i]);
    prefix = events;
done:
    free(data);
    return prefix;
}

// Losing the index, even in the middle of a write, only costs a replay.
// Never replace a link, and never publish a partial image.
static void replace(Verification *v, unsigned char *data, size_t n) {
    struct stat st;
    if (fstatat(v->fd, v->name, &st, AT_SYMLINK_NOFOLLOW) == 0 && !S_ISREG(st.st_mode)) return;
    Key checksum = {0};
    object_key(data, n, checksum);
    char tmp[64];
    snprintf(tmp, sizeof tmp, ".pending-%ld", (long)getpid());
    int fd = openat(v->fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return;
    // A file size limit on this optional write must not kill a writer
    // after the actual checkpoint has already committed.
    struct sigaction ignore = {.sa_handler = SIG_IGN}, previous;
    sigemptyset(&ignore.sa_mask);
    int ok = sigaction(SIGXFSZ, &ignore, &previous) == 0;
    if (ok) {
        ok = transfer(fd, checksum, sizeof checksum, 1) && transfer(fd, data, n, 1);
        sigaction(SIGXFSZ, &previous, NULL);
    }
    if (close(fd) || !ok || renameat(v->fd, tmp, v->fd, v->name)) unlinkat(v->fd, tmp, 0);
}

void verification_save(Verification *v, const Catalog *c, const char *appended,
                       const Identity *ids, size_t id_count) {
    if (v->fd < 0 || !v->count) return;
    size_t events = c->count + (appended != NULL);
    compact(v);
    size_t refs = v->count;
    size_t n = sizeof(Header) + id_count * sizeof(Identity) + (events + refs) * sizeof(Key);
    if (n > MAX_BYTES) return;
    unsigned char *data = malloc(n);
    if (!data) return;
    Header header = {.profile = ACCORD_PROFILE, .version = 1, .events = (uint32_t)events,
                     .identities = (uint32_t)id_count, .dependencies = (uint32_t)refs};
    memcpy(data, &header, sizeof header);
    unsigned char *p = data + sizeof header;
    if (id_count) memcpy(p, ids, id_count * sizeof(Identity));
    p += id_count * sizeof(Identity);
    if (c->count) memcpy(p, c->keys, c->count * sizeof(Key));
    p += c->count * sizeof(Key);
    if (appended) {
        memcpy(p, appended, sizeof(Key));
        p += sizeof(Key);
    }
    memcpy(p, v->refs, refs * sizeof(Key));
    replace(v, data, n);
    free(data);
}
