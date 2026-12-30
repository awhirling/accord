#ifndef ACCORD_SNAPSHOT_H
#define ACCORD_SNAPSHOT_H
#include "record.h"
#include <sys/stat.h>

enum { FILE_LIMIT = 1024, DEF_LIMIT = 1024, PATH_LIMIT = 4095,
       PROJECT_LIMIT = 64 * 1024 * 1024 };
typedef struct {
    char *p;
    size_t n, cap;
} Bytes;

typedef struct {
    char *path;
    int source, executable, verbatim;
    Key key;
    size_t first_member, member_count;
    Bytes contents;
    struct stat original;
} Entry;

typedef struct {
    char id[ID_LEN + 1];
    char label[129];
    Key key, parts[4];
    Bytes text, projection;
    int fn, assigned;
} Definition;

// The graph stays in ID order. Members keeps the presentation order of
// each source file as a slice of references into the verified graph.
typedef struct {
    Entry files[FILE_LIMIT];
    Definition defs[DEF_LIMIT];
    Definition *members[DEF_LIMIT];
    size_t file_count, def_count;
    Key key;
} Snapshot;

void append(Bytes *b, const char *p, size_t n);
Snapshot *read_snapshot(int dir, const char *key);
void release_snapshot(Snapshot *s);
void compare_snapshots(Snapshot *before, Snapshot *after, int json);
void read_inputs(int store, const char *root, Entry *files, size_t count);
void materialize(int store, const char *destination, const Entry *files, size_t count);
void validate_path(const char *path);
#endif
