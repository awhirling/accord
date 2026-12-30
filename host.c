// Compiler B runs pure stdin/stdout programs. Keep file descriptors and
// publication here. store.apace defines keys and graph.apace projects sources.
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "host.h"
#include "verification.h"
static const char *graph;
static const char *worker;
static const char *comparison;
static const char *history;
static const char *reading;
static const char *role;
extern char **environ;

_Noreturn void fail(const char *message) {
    fprintf(stderr, "accord: %s\n", message);
    if (reading) fprintf(stderr, "While reading %s %s\n", role, reading);
    exit(1);
}

_Noreturn void io_error(const char *action) {
    fprintf(stderr, "accord: %s: %s\n", action, strerror(errno));
    if (reading) fprintf(stderr, "While reading %s %s\n", role, reading);
    exit(1);
}

void send_all(int fd, const void *data, size_t size) {
    const unsigned char *p = data;
    while (size) {
        ssize_t n = write(fd, p, size);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) io_error("write");
        if (!n) fail("short write");
        p += n;
        size -= (size_t)n;
    }
}

// Always reserve an extra byte to detect excess input, including on pipes.
size_t capture(int fd, void *data, size_t capacity) {
    size_t used = 0;
    while (used < capacity) {
        ssize_t n = read(fd, (unsigned char *)data + used, capacity - used);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) io_error("read");
        if (!n) break;
        used += (size_t)n;
    }
    return used;
}

static void spawn_check(int error) {
    if (error) {
        errno = error;
        io_error("start Apace worker");
    }
}

// The bounded programs read their full request before sending a response.
static size_t exchange(const char *program, const void *prefix, size_t prefix_size,
                       const void *bytes, size_t size, char *reply, size_t capacity) {
    int input[2], output[2];
    if (pipe(input) || pipe(output)) io_error("pipe");
    posix_spawn_file_actions_t actions;
    spawn_check(posix_spawn_file_actions_init(&actions));
    spawn_check(posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO));
    spawn_check(posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO));
    spawn_check(posix_spawn_file_actions_adddup2(&actions, output[1], STDERR_FILENO));
    // A pipe may already occupy a standard descriptor if the caller closed it.
    for (int i = 0; i < 2; i++) {
        if (input[i] > STDERR_FILENO) spawn_check(posix_spawn_file_actions_addclose(&actions, input[i]));
        if (output[i] > STDERR_FILENO) spawn_check(posix_spawn_file_actions_addclose(&actions, output[i]));
    }
    pid_t pid;
    char *args[] = { (char *)program, NULL };
    spawn_check(posix_spawn(&pid, program, &actions, NULL, args, environ));
    posix_spawn_file_actions_destroy(&actions);
    close(input[0]);
    close(output[1]);
    send_all(input[1], prefix, prefix_size);
    send_all(input[1], bytes, size);
    close(input[1]);
    size_t n = capture(output[0], reply, capacity);
    close(output[0]);
    int status;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) io_error("wait");
    if (!WIFEXITED(status)) fail("Apace worker interrupted");
    if (WEXITSTATUS(status) == 1 && program == graph && n == 1) {
        switch (reply[0]) {
        case 1: fail("malformed managed source");
        case 2: fail("managed source exceeds reader limits");
        case 3: fail("each source needs one (apace 0) header");
        case 4: fail("malformed function or record");
        case 5: fail("duplicate definition ID");
        case 6: fail("invalid reference or call binding");
        }
    }
    if (WEXITSTATUS(status) == 1 && program == comparison) {
        if (n) fail("invalid comparison input");
        fail("cannot compare snapshots with different kinds for the same definition ID");
    }
    if (WEXITSTATUS(status) == 1) return 0;
    if (WEXITSTATUS(status) || n >= capacity) fail("Apace worker failed");
    return n;
}

size_t project_source(const void *data, size_t size, char *output) {
    if (!size) return 0;
    size_t n = exchange(graph, NULL, 0, data, size, output, PROJECTION_MAX + 1);
    if (!n || memchr(output, 0, n)) fail("invalid source response");
    output[n] = 0;
    return n;
}

size_t compare_rows(const char *data, size_t size, unsigned char *out, size_t capacity) {
    return exchange(comparison, NULL, 0, data, size, (char *)out, capacity);
}

int history_decision(const void *data, size_t size) {
    char reply[2];
    if (exchange(history, NULL, 0, data, size, reply, sizeof reply) != 1)
        fail("invalid history response");
    return (unsigned char)reply[0];
}

int verify_batch(const void *bytes, size_t size) {
    char reply[2];
    return exchange(worker, "B\0", 2, bytes, size, reply, sizeof reply) == 1 && reply[0] == 1;
}

static void run(char op, const char *key, const void *bytes, size_t size, char *reply) {
    size_t len = strlen(key);
    if (len > MAX_KEY) fail("invalid object key");
    unsigned char header[MAX_KEY + 2] = { (unsigned char)op, (unsigned char)len };
    memcpy(header + 2, key, len);
    size_t n = exchange(worker, header, len + 2, bytes, size, reply, MAX_KEY + 1);
    if (!n && op == 'L') fail("invalid object key");
    if (!n && op == 'V') fail("object does not match its key");
    if (!n || reply[0] == '.' ||
        memchr(reply, '/', n) || memchr(reply, 0, n)) fail("invalid Apace worker response");
    reply[n] = 0;
}

static int open_objects(const char *root, int create, int optional) {
    int flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC;
    int parent = open(root, flags);
    if (parent < 0) io_error("open store directory");
    if (create && mkdirat(parent, "objects", 0700) && errno != EEXIST)
        io_error("create objects directory");
    int dir = openat(parent, "objects", flags);
    if (dir < 0 && optional && errno == ENOENT) {
        close(parent);
        return -1;
    }
    if (dir < 0) io_error("open objects directory");
    struct stat st;
    if (fstat(dir, &st)) io_error("inspect objects directory");
    if (st.st_uid != geteuid() || (st.st_mode & 077))
        fail("objects directory must be private and owned by this user");
    if (create && fsync(parent)) io_error("sync store directory");
    close(parent);
    return dir;
}

int objects(const char *root, int create) {
    return open_objects(root, create, 0);
}

int existing_objects(const char *root) {
    return open_objects(root, 0, 1);
}

static size_t read_object(int dir, const char *name, void *bytes) {
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) io_error("open object");
    struct stat st;
    if (fstat(fd, &st)) io_error("inspect object");
    if (!S_ISREG(st.st_mode)) fail("expected a regular object file");
    size_t size = capture(fd, bytes, MAX_BYTES + 1);
    if (close(fd)) io_error("close object");
    if (size > MAX_BYTES) fail("oversized stored object");
    return size;
}

static int staging_dir = -1;
static char pending[64];

static void discard(void) {
    if (staging_dir >= 0) unlinkat(staging_dir, pending, 0);
}

static void publish(int dir, const char *name, const void *bytes, size_t size) {
    int fd = -1;
    for (int i = 0; i < 1024; i++) {
        snprintf(pending, sizeof pending, ".stage-%ld-%d", (long)getpid(), i);
        fd = openat(dir, pending, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (fd >= 0) break;
        if (errno != EEXIST) io_error("stage object");
    }
    if (fd < 0) fail("no staging slot available");
    staging_dir = dir;
    send_all(fd, bytes, size);
    if (fchmod(fd, 0400) || fsync(fd) || close(fd)) io_error("seal object");

    // linkat creates a name only if absent, even with concurrent writers.
    if (linkat(dir, pending, dir, name, 0)) {
        if (errno != EEXIST) io_error("publish object");
        unsigned char *existing = malloc(MAX_BYTES + 1);
        if (!existing) io_error("allocate comparison buffer");
        size_t found = read_object(dir, name, existing);
        // Equality to the exact bytes already keyed by Apace also verifies
        // the existing object's length and digest without a second hash.
        if (found != size || memcmp(existing, bytes, size))
            fail("different bytes at this key, existing object left untouched");
        free(existing);
    }
    if (unlinkat(dir, pending, 0)) io_error("remove staging name");
    staging_dir = -1;
    if (fsync(dir)) io_error("sync objects directory");
}

void object_key(const void *bytes, size_t size, Key key) {
    if (size > MAX_BYTES) fail("object exceeds the 16 MiB limit");
    run('K', "", bytes, size, key);
}

void save_object(int dir, const void *bytes, size_t size, Key key) {
    object_key(bytes, size, key);
    publish(dir, key, bytes, size);
}

// During one history replay, retain verified immutable inputs shared across
// revisions. A collision or full buffer just causes another verified read.
typedef struct {
    Key key;
    size_t offset, size;
} Held;

enum { SLOTS = 4096 };
static struct {
    int dir;
    Held slots[SLOTS];
    size_t used;
    unsigned char data[MAX_BYTES];
} *held;

static Verification *tracking;

void track_reads(Verification *v) {
    tracking = v;
}

void hold_objects(int dir) {
    held = calloc(1, sizeof *held);
    if (held) held->dir = dir;
}

void release_objects(void) {
    tracking = NULL;
    free(held);
    held = NULL;
}

static Held *lookup(int dir, const char *key) {
    if (!held || dir != held->dir) return NULL;
    unsigned index = 0;
    for (const char *p = key; *p; p++) index = index * 31 + (unsigned char)*p;
    return &held->slots[index % SLOTS];
}

void retain_object(int dir, const char *key, const void *bytes, size_t size) {
    Held *slot = lookup(dir, key);
    if (slot && size <= MAX_BYTES - held->used) {
        strcpy(slot->key, key);
        slot->offset = held->used;
        slot->size = size;
        memcpy(held->data + held->used, bytes, size);
        held->used += size;
    }
}

size_t load_object(int dir, const char *key, void *bytes, const char *expected) {
    Held *slot = lookup(dir, key);
    if (slot && *slot->key && !strcmp(slot->key, key)) {
        if (tracking) verification_track(tracking, key);
        memcpy(bytes, held->data + slot->offset, slot->size);
        return slot->size;
    }
    Key name, checked;
    run('L', key, NULL, 0, name);
    reading = name;
    role = expected;
    size_t size = read_object(dir, name, bytes);
    run('V', name, bytes, size, checked);
    reading = NULL;
    if (tracking) verification_track(tracking, name);
    retain_object(dir, name, bytes, size);
    return size;
}

size_t input_bytes(const char *path, void *bytes) {
    int fd = STDIN_FILENO;
    if (path && strcmp(path, "-")) {
        fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        if (fd < 0) io_error("open input");
        struct stat st;
        if (fstat(fd, &st)) io_error("inspect input");
        if (!S_ISREG(st.st_mode)) fail("expected a regular input file or stdin");
    }
    size_t size = capture(fd, bytes, MAX_BYTES + 1);
    if (fd != STDIN_FILENO && close(fd)) io_error("close input");
    if (size > MAX_BYTES) fail("object exceeds the 16 MiB limit");
    return size;
}

int main(int argc, char **argv) {
    if (argc < 6) goto usage;
    graph = argv[1];
    worker = argv[2];
    comparison = argv[3];
    history = argv[4];
    verification_init(argv[0]);
    argv += 5;
    argc -= 5;
    const char *op = argv[0];
    int put = !strcmp(op, "put"), get = !strcmp(op, "get");
    int key = !strcmp(op, "key"), verify = !strcmp(op, "verify");
    umask(077);
    signal(SIGPIPE, SIG_IGN);
    if (atexit(discard)) fail("cannot register staging cleanup");
    if (history_command(argc, argv)) return 0;
    if ((!strcmp(op, "snapshot") && argc >= 3 && (argc - 3) % 2 == 0) ||
        (!strcmp(op, "diff") && (argc == 4 || (argc == 5 && !strcmp(argv[4], "--json")))) ||
        (!strcmp(op, "checkout") && argc == 4) ||
        ((!strcmp(op, "program") || !strcmp(op, "verify-snapshot")) && argc == 3)) {
        snapshot_command(argc, argv);
        return 0;
    }
    if (!((key && (argc == 1 || argc == 2)) || (put && (argc == 2 || argc == 3)) ||
          ((get || verify) && argc == 3))) goto usage;
    unsigned char *bytes = malloc(MAX_BYTES + 1);
    if (!bytes) io_error("allocate object buffer");
    char name[MAX_KEY + 1];
    size_t size;
    if (key || put) {
        size = input_bytes(argv[put ? 2 : 1], bytes);
        if (put) {
            int dir = objects(argv[1], 1);
            save_object(dir, bytes, size, name);
            close(dir);
        } else object_key(bytes, size, name);
    } else {
        int dir = objects(argv[1], 0);
        size = load_object(dir, argv[2], bytes, "object");
        close(dir);
        strcpy(name, argv[2]);
    }
    if (get) send_all(STDOUT_FILENO, bytes, size);
    else {
        send_all(STDOUT_FILENO, name, strlen(name));
        send_all(STDOUT_FILENO, "\n", 1);
    }
    free(bytes);
    return 0;

usage:
    fputs("Usage: accord key [FILE|-]\n"
          "       accord put STORE [FILE|-]\n"
          "       accord get STORE 'KEY'\n"
          "       accord verify STORE 'KEY'\n"
          "       accord snapshot STORE ROOT [--source PATH | --file PATH]...\n"
          "       accord verify-snapshot STORE 'KEY'\n"
          "       accord diff STORE 'BEFORE' 'AFTER' [--json]\n"
          "       accord program STORE 'KEY'\n"
          "       accord id\n"
          "       accord checkpoint STORE PROJECT 'SNAPSHOT' --parent 'REVISION'|none --author ID --event ID [--note FILE|-]\n"
          "       accord restore STORE PROJECT 'TARGET' --parent 'REVISION' --author ID --event ID [--note FILE|-]\n"
          "       accord head|log STORE PROJECT\n"
          "       accord verify-history STORE PROJECT [--full]\n"
          "       accord receipt STORE PROJECT EVENT\n"
          "       accord resolve STORE PROJECT 'REVISION'\n"
          "       accord checkout STORE 'KEY' DEST\n", stderr);
    return 2;
}
