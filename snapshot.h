#ifndef ACCORD_SNAPSHOT_H
#define ACCORD_SNAPSHOT_H
#include "host.h"
#include <sys/stat.h>

enum { FILE_LIMIT = 1024, PATH_LIMIT = 4095, PROJECT_LIMIT = 64 * 1024 * 1024 };
typedef struct {
    char *p;
    size_t n, cap;
} Bytes;

typedef struct {
    char *path;
    int source, executable;
    Bytes contents;
    struct stat original;
} Entry;

void read_inputs(int store, const char *root, Entry *files, size_t count);
void materialize(int store, const char *destination, const Entry *files, size_t count);
void validate_path(const char *path);
#endif
