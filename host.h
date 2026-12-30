#ifndef ACCORD_HOST_H
#define ACCORD_HOST_H
#include <stddef.h>

enum { MAX_BYTES = 16 * 1024 * 1024, MAX_KEY = 74, SOURCE_MAX = 1048576,
       PROJECTION_MAX = 2097152 };
typedef char Key[MAX_KEY + 1];

_Noreturn void fail(const char *message);
_Noreturn void io_error(const char *action);
void send_all(int fd, const void *data, size_t size);
size_t capture(int fd, void *data, size_t capacity);
int objects(const char *root, int create);
void save_object(int dir, const void *bytes, size_t size, Key key);
void object_key(const void *bytes, size_t size, Key key);
size_t compare_rows(const char *data, size_t size, unsigned char *out, size_t capacity);
size_t load_object(int dir, const char *key, void *bytes);
size_t project_source(const void *data, size_t size, char *output);
void snapshot_command(int argc, char **argv);
#endif
