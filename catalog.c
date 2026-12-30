// Keep the head and all event receipts in one atomic replacement. A project's
// first publication installs its directory with the catalog already inside.
#define _GNU_SOURCE
#define _DARWIN_C_SOURCE
#include "catalog.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <unistd.h>

static const int directory = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

#ifdef ACCORD_TEST_CRASH
void interrupt_at(const char *point) {
    const char *stop = getenv("ACCORD_TEST_CRASH");
    if (stop && !strcmp(stop, point)) _exit(86);
}
#endif

static void lock(int dir, int operation) {
    while (flock(dir, operation)) if (errno != EINTR) io_error("lock checkpoint catalog");
}

static void sync_dir(int dir) {
    if (fsync(dir)) io_error("sync checkpoint directory");
}

static int open_project(int dir, const char *name) {
    int fd = openat(dir, name, directory);
    if (fd < 0 && errno == ENOENT) return -1;
    if (fd < 0) io_error("open checkpoint directory");
    struct stat st;
    if (fstat(fd, &st)) io_error("inspect checkpoint directory");
    if (st.st_uid != geteuid() || (st.st_mode & 077)) fail("expected private checkpoint directory");
    return fd;
}

// Call with the store directory locked. A missing catalog inside an existing
// project is damage, never an invitation to start a second root.
static Bytes image(int project) {
    if (project < 0) return (Bytes){0};
    int fd = openat(project, "catalog", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) io_error("open checkpoint catalog");
    struct stat st;
    if (fstat(fd, &st)) io_error("inspect checkpoint catalog");
    if (!S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > MAX_BYTES ||
        st.st_uid != geteuid() || (st.st_mode & 077)) fail("invalid checkpoint catalog");
    size_t n = (size_t)st.st_size;
    char *p = malloc(n + 1);
    if (!p) io_error("allocate catalog");
    if (capture(fd, p, n + 1) != n || memchr(p, 0, n)) fail("damaged checkpoint catalog");
    if (close(fd)) io_error("close checkpoint catalog");
    p[n] = 0;
    return (Bytes){p, n, n + 1};
}

Catalog read_catalog(int dir, const char *project) {
    Catalog c = {0};
    char name[64];
    snprintf(name, sizeof name, ".checkpoints-%s", project);
    lock(dir, LOCK_SH);
    int fd = open_project(dir, name);
    if (fd >= 0) {
        // Finish a possible interrupted rename before acknowledging a retry.
        sync_dir(fd);
        sync_dir(dir);
        c.image = image(fd);
        close(fd);
    }
    lock(dir, LOCK_UN);
    if (!c.image.n) return c;

    const char *p = c.image.p;
    Key stored, actual;
    read_key(&p, stored);
    expect(&p, "\n");
    object_key(p, strlen(p), actual);
    if (strcmp(actual, stored)) fail("damaged checkpoint catalog");
    expect(&p, "(checkpoints 0 ");
    expect(&p, project);
    expect(&p, ")\n");
    if (!*p) fail("empty checkpoint catalog");
    c.keys = calloc(1 + strlen(p) / 68, sizeof(Key)); // shortest key plus LF
    if (!c.keys) io_error("allocate event index");
    while (*p) {
        read_key(&p, c.keys[c.count++]);
        expect(&p, "\n");
    }
    return c;
}

void free_catalog(Catalog *c) {
    free(c->image.p);
    free(c->keys);
}

static Bytes extended(const Catalog *before, const char *project, const char *key) {
    Bytes payload = {0}, result = {0};
    if (before->image.n) {
        const char *first = strchr(before->image.p, '\n') + 1;
        append(&payload, first, strlen(first));
    } else {
        char header[64];
        int n = snprintf(header, sizeof header, "(checkpoints 0 %s)\n", project);
        append(&payload, header, (size_t)n);
    }
    append(&payload, key, strlen(key));
    append(&payload, "\n", 1);
    Key checksum;
    object_key(payload.p, payload.n, checksum);
    append(&result, checksum, strlen(checksum));
    append(&result, "\n", 1);
    append(&result, payload.p, payload.n);
    free(payload.p);
    return result;
}

static int staging_store = -1, staging_dir = -1;
static char pending[64];

static void discard(void) {
    if (staging_dir >= 0) {
        unlinkat(staging_dir, "catalog", 0);
        close(staging_dir);
        staging_dir = -1;
    }
    if (staging_store >= 0) {
        unlinkat(staging_store, pending, AT_REMOVEDIR);
        staging_store = -1;
    }
}

static void stage(int dir, Bytes data) {
    static int registered;
    if (!registered && atexit(discard)) fail("cannot register catalog cleanup");
    registered = 1;
    for (int i = 0; i < 1024; i++) {
        snprintf(pending, sizeof pending, ".stage-history-%ld-%d", (long)getpid(), i);
        if (!mkdirat(dir, pending, 0700)) {
            staging_store = dir;
            break;
        }
        if (errno != EEXIST) io_error("stage catalog directory");
    }
    if (staging_store < 0) fail("no catalog staging slot available");
    staging_dir = openat(dir, pending, directory);
    if (staging_dir < 0) io_error("open staging directory");
    int fd = openat(staging_dir, "catalog", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) io_error("stage catalog");
    send_all(fd, data.p, data.n);
    if (fchmod(fd, 0400) || fsync(fd) || close(fd)) io_error("seal catalog");
    sync_dir(staging_dir);
    sync_dir(dir);
}

int commit_catalog(int dir, const char *project, const Catalog *before, const char *key) {
    Bytes next = extended(before, project, key);
    stage(dir, next);
    free(next.p);
    interrupt_at("staged");
    char name[64];
    snprintf(name, sizeof name, ".checkpoints-%s", project);
    lock(dir, LOCK_EX);
    int fd = open_project(dir, name);
    Bytes now = image(fd);
    // Compare every event, including unchanged outcomes that did not move
    // the head. If another writer won, re-run event lookup on its catalog.
    int same = now.n == before->image.n &&
               (!now.n || !memcmp(now.p, before->image.p, now.n));
    free(now.p);
    if (same) {
        interrupt_at("before-rename");
        if (fd < 0) {
            if (renameat(dir, pending, dir, name)) io_error("start checkpoint history");
            // The open descriptor now points to the committed directory.
            fd = staging_dir;
            staging_store = staging_dir = -1;
        } else if (renameat(staging_dir, "catalog", fd, "catalog")) {
            io_error("publish checkpoint");
        }
        interrupt_at("renamed");
        sync_dir(fd);
        if (staging_dir >= 0) sync_dir(staging_dir);
        sync_dir(dir);
        interrupt_at("synced");
    }
    if (fd >= 0) close(fd);
    lock(dir, LOCK_UN);
    discard();
    return same;
}
