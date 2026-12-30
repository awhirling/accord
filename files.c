// Only the explicitly selected relative paths are interpreted as project data.
#define _GNU_SOURCE
#define _DARWIN_C_SOURCE
#include "snapshot.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const int dir_flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

static int valid_utf8(const unsigned char *p) {
    while (*p) {
        unsigned c = *p++;
        if (c < 128) continue;
        if (c < 0xc2 || c > 0xf4) return 0;
        // Exclude overlong sequences, surrogate code points and values > U+10FFFF.
        if ((c == 0xe0 && *p < 0xa0) || (c == 0xed && *p >= 0xa0) ||
            (c == 0xf0 && *p < 0x90) || (c == 0xf4 && *p >= 0x90)) return 0;
        int extra = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
        while (extra--) if ((*p++ & 0xc0) != 0x80) return 0;
    }
    return 1;
}

void validate_path(const char *path) {
    if (!*path || strlen(path) > PATH_LIMIT || !valid_utf8((const unsigned char *)path) ||
        strchr(path, '\\') || (((path[0] >= 'A' && path[0] <= 'Z') ||
        (path[0] >= 'a' && path[0] <= 'z')) && path[1] == ':'))
        fail("invalid project path");
    for (;;) {
        size_t n = strcspn(path, "/");
        if (!n || n > 255 || (n == 1 && *path == '.') || (n == 2 && !memcmp(path, "..", 2)))
            fail("invalid path component");
        if (!path[n]) break;
        path += n + 1;
    }
}

static struct stat metadata(int fd) {
    struct stat st;
    if (fstat(fd, &st)) io_error("inspect project entry");
    return st;
}

static int same_file(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

static int same_version(struct stat a, struct stat b) {
#ifdef __APPLE__
    struct timespec x = a.st_ctimespec, y = b.st_ctimespec;
#else
    struct timespec x = a.st_ctim, y = b.st_ctim;
#endif
    return same_file(a, b) && a.st_mode == b.st_mode && a.st_size == b.st_size &&
           x.tv_sec == y.tv_sec && x.tv_nsec == y.tv_nsec;
}

// Protect both the object directory and its private catalog directories,
// even when a caller selects a catalog directory directly as a root.
static void outside_store(int dir, int store) {
    struct stat parent, objects = metadata(store);
    if (fstatat(dir, "..", &parent, 0)) io_error("inspect project parent");
    if (same_file(metadata(dir), objects) || same_file(parent, objects))
        fail("object storage is outside the project");
}

// Check the actual directory entry, including on a case-insensitive or
// normalization-insensitive filesystem. Opening the name alone is insufficient.
static void exact_name(int parent, const char *name) {
    int copy = openat(parent, ".", dir_flags);
    if (copy < 0) io_error("reopen directory");
    DIR *d = fdopendir(copy);
    if (!d) io_error("list directory");
    int found = 0;
    struct dirent *entry;
    while ((entry = readdir(d))) {
        if (!strcmp(entry->d_name, name)) { found = 1; break; }
    }
    closedir(d);
    if (!found) fail("path spelling differs or aliases another name");
}

static int member(int root, int store, const char *path, int create) {
    char copy[PATH_LIMIT + 1];
    strcpy(copy, path);  // already validated
    int parent = root;
    char *leaf = copy, *slash;
    while ((slash = strchr(leaf, '/'))) {
        *slash = 0;
        if (create && mkdirat(parent, leaf, 0700) && errno != EEXIST)
            io_error("create project directory");
        int child = openat(parent, leaf, dir_flags);
        if (child < 0) io_error("open project directory");
        outside_store(child, store);
        exact_name(parent, leaf);
        if (parent != root) close(parent);
        parent = child;
        leaf = slash + 1;
    }
    int flags = create ? O_CREAT | O_EXCL | O_WRONLY : O_RDONLY | O_NONBLOCK;
    int fd = openat(parent, leaf, flags | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) io_error(create ? "create checkout file" : "open project file");
    exact_name(parent, leaf);
    if (parent != root) close(parent);
    return fd;
}

void read_inputs(int store, const char *root, Entry *files, size_t count) {
    int dir = open(root, dir_flags);
    if (dir < 0) io_error("open project root");
    outside_store(dir, store);
    size_t remaining = PROJECT_LIMIT;
    for (size_t i = 0; i < count; i++) {
        Entry *e = &files[i];
        int fd = member(dir, store, e->path, 0);
        struct stat st = metadata(fd);
        if (!S_ISREG(st.st_mode) || st.st_nlink != 1) fail("expected a regular file without hard links");
        if (st.st_size < 0 || st.st_size > MAX_BYTES || (size_t)st.st_size > remaining)
            fail("file or project exceeds capacity");
        e->original = st;
        e->executable = (st.st_mode & 0111) != 0;
        if (e->source && e->executable) fail("managed sources must be plain files");
        e->contents.n = (size_t)st.st_size;
        e->contents.p = malloc(e->contents.n + 1);
        if (!e->contents.p) io_error("allocate file capture");
        size_t n = capture(fd, e->contents.p, e->contents.n + 1);
        if (n != e->contents.n || !same_version(st, metadata(fd)))
            fail("file changed during capture");
        remaining -= n;
        if (close(fd)) io_error("close project file");
    }
    // Check all names again after the last read. Never reopen a source for
    // parsing or hashing. Every object is derived from the held buffers.
    for (size_t i = 0; i < count; i++) {
        int fd = member(dir, store, files[i].path, 0);
        if (!same_version(files[i].original, metadata(fd))) fail("project changed during capture");
        close(fd);
    }
    int current = open(root, dir_flags);
    if (current < 0 || !same_file(metadata(dir), metadata(current)))
        fail("project root changed during capture");
    close(current);
    close(dir);
}

static int stage_parent = -1, stage_fd = -1;
static char stage_name[64];
static const Entry *staged;
static size_t started;

// Roll back only the selected paths, including the file whose write failed.
// A directory listing can itself be incomplete under a filesystem limit.
static void clear_entry(int fd, char *path) {
    char *slash = strchr(path, '/');
    if (!slash) {
        unlinkat(fd, path, 0);
        return;
    }
    *slash = 0;
    int child = openat(fd, path, dir_flags);
    if (child < 0) return;
    clear_entry(child, slash + 1);
    close(child);
    unlinkat(fd, path, AT_REMOVEDIR);
}

static void cleanup(void) {
    if (stage_parent < 0) return;
    while (started) {
        char path[PATH_LIMIT + 1];
        strcpy(path, staged[--started].path);
        clear_entry(stage_fd, path);
    }
    if (stage_fd >= 0) close(stage_fd);
    unlinkat(stage_parent, stage_name, AT_REMOVEDIR);
}

void materialize(int store, const char *destination, const Entry *files, size_t count) {
    char *copy = strdup(destination);
    if (!copy) io_error("allocate destination");
    char *slash = strrchr(copy, '/');
    const char *leaf = slash ? slash + 1 : copy;
    if (!*leaf || !strcmp(leaf, ".") || !strcmp(leaf, "..")) fail("expected a new directory name");
    if (slash) *slash = 0;
    int parent = open(!slash ? "." : slash == copy ? "/" : copy, dir_flags);
    if (parent < 0) io_error("open checkout parent");
    outside_store(parent, store);
    struct stat st;
    if (fstatat(parent, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT)
        fail("checkout destination must be absent");

    if (atexit(cleanup)) fail("cannot register checkout cleanup");
    for (int i = 0; i < 1024; i++) {
        snprintf(stage_name, sizeof stage_name, ".accord-checkout-%ld-%d", (long)getpid(), i);
        if (!strcmp(leaf, stage_name)) continue;
        if (mkdirat(parent, stage_name, 0700) == 0) { stage_parent = parent; break; }
        if (errno != EEXIST) io_error("create private checkout");
    }
    if (stage_parent < 0) fail("cannot create private checkout");
    stage_fd = openat(parent, stage_name, dir_flags);
    if (stage_fd < 0) io_error("open private checkout");
    staged = files;
    for (size_t i = 0; i < count; i++) {
        const Entry *e = &files[i];
        started = i + 1;
        int fd = member(stage_fd, store, e->path, 1);
        send_all(fd, e->contents.p, e->contents.n);
        if (fchmod(fd, e->executable ? 0700 : 0600) || close(fd))
            io_error("finish checkout file");
    }
    // A new destination appearing during reconstruction wins the race.
#ifdef __APPLE__
    if (renameatx_np(parent, stage_name, parent, leaf, RENAME_EXCL))
#else
    if (renameat2(parent, stage_name, parent, leaf, RENAME_NOREPLACE))
#endif
        io_error("publish checkout");
    stage_parent = -1;
    close(stage_fd);
    close(parent);
    free(copy);
}
