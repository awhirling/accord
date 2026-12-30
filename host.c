// Compiler B runs a pure stdin/stdout program. Keep file descriptors and
// publication here. store.apace defines valid keys and verifies held bytes.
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

enum { MAX_BYTES = 16 * 1024 * 1024, MAX_KEY = 74 };
static const char *worker;
extern char **environ;

static void fail(const char *message) {
    fprintf(stderr, "accord: %s\n", message);
    exit(1);
}

static void io_error(const char *action) {
    fprintf(stderr, "accord: %s: %s\n", action, strerror(errno));
    exit(1);
}

static void send_all(int fd, const void *data, size_t size) {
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
static size_t capture(int fd, void *data, size_t capacity) {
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

// A request consists of one operation byte, a key length byte, the key
// and the payload. The only successful reply is a bounded object name.
static void run(char op, const char *key, const void *bytes, size_t size, char *reply) {
    size_t len = strlen(key);
    if (len > MAX_KEY) fail("invalid object key");
    int input[2], output[2];
    if (pipe(input) || pipe(output)) io_error("pipe");
    posix_spawn_file_actions_t actions;
    spawn_check(posix_spawn_file_actions_init(&actions));
    spawn_check(posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO));
    spawn_check(posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO));
    // A pipe may already occupy a standard descriptor if the caller closed it.
    for (int i = 0; i < 2; i++) {
        if (input[i] > STDOUT_FILENO) spawn_check(posix_spawn_file_actions_addclose(&actions, input[i]));
        if (output[i] > STDOUT_FILENO) spawn_check(posix_spawn_file_actions_addclose(&actions, output[i]));
    }
    pid_t pid;
    char *args[] = { (char *)worker, NULL };
    spawn_check(posix_spawn(&pid, worker, &actions, NULL, args, environ));
    posix_spawn_file_actions_destroy(&actions);
    close(input[0]);
    close(output[1]);
    unsigned char header[] = { (unsigned char)op, (unsigned char)len };
    send_all(input[1], header, sizeof header);
    send_all(input[1], key, len);
    send_all(input[1], bytes, size);
    close(input[1]);
    size_t n = capture(output[0], reply, MAX_KEY + 1);
    close(output[0]);
    int status;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) io_error("wait");
    if (!WIFEXITED(status)) fail("Apace worker interrupted");
    if (WEXITSTATUS(status) == 1 && op == 'L') fail("invalid object key");
    if (WEXITSTATUS(status) == 1 && op == 'V') fail("object does not match its key");
    if (WEXITSTATUS(status) || !n || n > MAX_KEY || reply[0] == '.' ||
        memchr(reply, '/', n) || memchr(reply, 0, n)) fail("invalid Apace worker response");
    reply[n] = 0;
}

static int objects(const char *root, int create) {
    int flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC;
    int parent = open(root, flags);
    if (parent < 0) io_error("open store directory");
    if (create && mkdirat(parent, "objects", 0700) && errno != EEXIST)
        io_error("create objects directory");
    int dir = openat(parent, "objects", flags);
    if (dir < 0) io_error("open objects directory");
    struct stat st;
    if (fstat(dir, &st)) io_error("inspect objects directory");
    if (st.st_uid != geteuid() || (st.st_mode & 077))
        fail("objects directory must be private and owned by this user");
    if (create && fsync(parent)) io_error("sync store directory");
    close(parent);
    return dir;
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

int main(int argc, char **argv) {
    if (argc < 3) goto usage;
    worker = argv[1];
    const char *op = argv[2];
    int put = !strcmp(op, "put"), get = !strcmp(op, "get");
    int key = !strcmp(op, "key"), verify = !strcmp(op, "verify");
    if (!((key && (argc == 3 || argc == 4)) || (put && (argc == 4 || argc == 5)) ||
          ((get || verify) && argc == 5))) goto usage;
    umask(077);
    signal(SIGPIPE, SIG_IGN);
    if (atexit(discard)) fail("cannot register staging cleanup");
    unsigned char *bytes = malloc(MAX_BYTES + 1);
    if (!bytes) io_error("allocate object buffer");
    char name[MAX_KEY + 1];
    size_t size;
    if (key || put) {
        const char *path = argv[put ? 4 : 3];
        int fd = STDIN_FILENO;
        if (path && strcmp(path, "-")) {
            fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
            if (fd < 0) io_error("open input");
            struct stat st;
            if (fstat(fd, &st)) io_error("inspect input");
            if (!S_ISREG(st.st_mode)) fail("expected a regular input file or stdin");
        }
        size = capture(fd, bytes, MAX_BYTES + 1);
        if (fd != STDIN_FILENO && close(fd)) io_error("close input");
        if (size > MAX_BYTES) fail("object exceeds the 16 MiB limit");
        run('K', "", bytes, size, name);
        if (put) {
            int dir = objects(argv[3], 1);
            publish(dir, name, bytes, size);
            close(dir);
        }
    } else {
        run('L', argv[4], NULL, 0, name);
        int dir = objects(argv[3], 0);
        size = read_object(dir, name, bytes);
        close(dir);
        char checked[MAX_KEY + 1];
        run('V', name, bytes, size, checked);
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
          "       accord verify STORE 'KEY'\n", stderr);
    return 2;
}
