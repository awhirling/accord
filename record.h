#ifndef ACCORD_RECORD_H
#define ACCORD_RECORD_H
#include "host.h"

enum { ID_LEN = 33 };
typedef char Id[ID_LEN + 1];

int take(const char **cursor, const char *prefix);
void expect(const char **cursor, const char *prefix);
void finish(const char *p);
int hex_digit(char c);
void read_id(const char **cursor, char *id);
void read_key(const char **cursor, Key key);
#endif
