#ifndef ACCORD_CATALOG_H
#define ACCORD_CATALOG_H
#include "snapshot.h"

// Only the catalog selects committed events. Keys appear oldest first.
typedef struct {
    Bytes image;
    Key *keys;
    size_t count;
} Catalog;
Catalog read_catalog(int dir, const char *project);
void free_catalog(Catalog *c);
int commit_catalog(int dir, const char *project, const Catalog *before, const char *key);

#ifdef ACCORD_TEST_CRASH
void interrupt_at(const char *point);
#else
#define interrupt_at(point) ((void)0)
#endif
#endif
