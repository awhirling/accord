#ifndef ACCORD_VERIFICATION_H
#define ACCORD_VERIFICATION_H
#include "catalog.h"
#include <stdint.h>

typedef struct {
    Id id;
    unsigned char kind;
    uint32_t last;
} Identity;

// An optional, local memo of an already verified catalog prefix. Catalog
// order includes unchanged receipts. Identity generations count revisions.
typedef struct Verification {
    int fd;
    char name[96];
    Key *refs;
    size_t count, capacity;
} Verification;

typedef void (*RecordReader)(void *context, const char *key, const char *p, size_t n);
void verification_init(const char *host);
void verification_open(Verification *v, int dir, const char *project);
size_t verification_resume(Verification *v, int dir, const Catalog *c,
                           Identity **ids, size_t *id_count, RecordReader reader, void *context);
void verification_track(Verification *v, const char *key);
void verification_save(Verification *v, const Catalog *c, const char *appended,
                       const Identity *ids, size_t id_count);
void verification_close(Verification *v);
#endif
