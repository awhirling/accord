#include "record.h"
#include <string.h>

int take(const char **cursor, const char *prefix) {
    size_t n = strlen(prefix);
    if (strncmp(*cursor, prefix, n)) return 0;
    *cursor += n;
    return 1;
}

void expect(const char **cursor, const char *prefix) {
    if (!take(cursor, prefix)) fail("malformed repository record");
}

void finish(const char *p) {
    expect(&p, ")\n");
    if (*p) fail("trailing data in repository record");
}

int hex_digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

void read_id(const char **cursor, char *id) {
    const char *p = *cursor;
    if (*p != '@') fail("expected ID");
    for (int i = 1; i < ID_LEN; i++)
        if (hex_digit(p[i]) < 0) fail("invalid ID");
    memcpy(id, p, ID_LEN);
    id[ID_LEN] = 0;
    *cursor += ID_LEN;
}

// Read one framed field. The store validates the full key before any lookup.
void read_key(const char **cursor, Key key) {
    const char *start = *cursor, *p = start;
    while (*p >= '0' && *p <= '9' && p - start < 8) p++;
    if (p == start || (*start == '0' && p > start + 1)) fail("invalid object reference");
    expect(&p, " h");
    for (int i = 0; i < 64; i++) if (hex_digit(*p++) < 0) fail("invalid object reference");
    memcpy(key, start, (size_t)(p - start));
    key[p - start] = 0;
    *cursor = p;
}
