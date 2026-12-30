// Pack the two verified indexes for compare.apace and render its merge steps.
// A step consumes one row from either side (add/remove), or both (a mask).
#include "snapshot.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { REMOVE = 64, ADD = 128, MAX_STEPS = 2 * FILE_LIMIT };
enum { ROLE = 1, MODE = 2, MEMBERS = 4, LAYOUT = 8, BYTES = 16 };
_Static_assert(DEF_LIMIT == 1024 && FILE_LIMIT == 1024 && MAX_KEY == 74,
               "keep compare.apace bounds in sync");

typedef struct {
    unsigned char step[MAX_STEPS + 1];
    size_t count;
} Steps;

// Each row contains a NUL-terminated identity, a kind byte and five
// NUL-terminated fields. An empty identity marks the end of each index.
static void field(Bytes *b, const char *value) {
    append(b, value, strlen(value) + 1);
}

static void definitions(Bytes *b, const Snapshot *s) {
    for (size_t i = 0; i < s->def_count; i++) {
        const Definition *d = &s->defs[i];
        field(b, d->id);
        append(b, d->fn ? "\1" : "\2", 1);
        field(b, d->key);
        for (int j = 0; j < 4; j++) field(b, d->parts[j]);
    }
    field(b, "");
}

static void paths(Bytes *b, Snapshot *s) {
    for (size_t i = 0; i < s->file_count; i++) {
        Entry *e = &s->files[i];
        field(b, e->path);
        char kind = e->source ? (e->verbatim ? 6 : 5) : (e->executable ? 4 : 3);
        append(b, &kind, 1);
        // Only canonical sources lack a stored key for their rendered bytes.
        if (e->source && !e->verbatim) object_key(e->contents.p, e->contents.n, e->key);
        field(b, e->key);
        Definition **members = s->members + e->first_member;
        for (size_t j = 0; j < e->member_count; j++) append(b, members[j]->id, ID_LEN);
        field(b, "");
        if (e->source) append(b, e->contents.p, e->contents.n);
        field(b, "");
        // Presentation comparison needs the part keys in declaration order,
        // even if that order differs from the graph. Fixed width, space padded.
        for (size_t j = 0; j < e->member_count; j++) {
            const Definition *d = members[j];
            for (int k = 0; k < (d->fn ? 4 : 2); k++) {
                char slot[MAX_KEY];
                memset(slot, ' ', sizeof slot);
                memcpy(slot, d->parts[k], strlen(d->parts[k]));
                append(b, slot, sizeof slot);
            }
        }
        field(b, "");
        field(b, "");
    }
    field(b, "");
}

static void compare(Bytes *input, size_t left, size_t right, int valid_bits, Steps *out) {
    out->count = compare_rows(input->p, input->n, out->step, sizeof out->step);
    free(input->p);
    size_t i = 0, j = 0;
    for (size_t k = 0; k < out->count; k++) {
        int step = out->step[k];
        if (step != ADD && step != REMOVE && (step & ~valid_bits))
            fail("invalid comparison mask");
        i += step != ADD;
        j += step != REMOVE;
    }
    if (i != left || j != right) fail("incomplete snapshot comparison");
}

static const char *change(int code) {
    return code == ADD ? "add" : code == REMOVE ? "remove" : "edit";
}

static const char *symbol(int code) {
    return code == ADD ? "+" : code == REMOVE ? "-" : "~";
}

// Paths may include tabs, newlines or quotes. Keep a single line per change.
static void quote(const char *s) {
    putchar('"');
    while (*s) {
        unsigned char c = (unsigned char)*s++;
        if (c == '"' || c == '\\') printf("\\%c", c);
        else if (c < 32 || c == 127) printf("\\u%04x", c);
        else putchar(c);
    }
    putchar('"');
}

static void definition_info(const Definition *d) {
    if (!d) fputs("null", stdout);
    else printf("{\"label\":\"%s\",\"key\":\"%s\"}", d->label, d->key);
}

static void definition_change(const Definition *a, const Definition *b, int code, int json) {
    const Definition *d = a ? a : b;
    const char *kind = d->fn ? "fn" : "type";
    const char *names[] = {"label", d->fn ? "export" : "shape", "contract", "body"};
    if (json) {
        printf("{\"change\":\"%s\",\"id\":\"%s\",\"kind\":\"%s\",\"before\":",
               change(code), d->id, kind);
        definition_info(a);
        fputs(",\"after\":", stdout);
        definition_info(b);
        fputs(",\"parts\":{", stdout);
    } else if (!a || !b) {
        printf("%s %s %s %s\n", symbol(code), kind, d->label, d->id);
        return;
    }
    int comma = 0;
    for (int i = 0; a && b && i < (d->fn ? 4 : 2); i++) {
        if (!(code & (1 << i))) continue;
        if (json) {
            printf("%s\"%s\":{\"before\":\"%s\",\"after\":\"%s\"}",
                   comma ? "," : "", names[i], a->parts[i], b->parts[i]);
            comma = 1;
        } else if (i == 0) {
            printf("~ %s %s.label -> %s %s\n", kind, a->label, b->label, d->id);
        } else {
            printf("~ %s %s.%s %s\n", kind, b->label, names[i], d->id);
        }
    }
    if (json) fputs("}}", stdout);
}

static const char *role(const Entry *e) { return e->source ? "source" : "file"; }
static const char *mode(const Entry *e) { return e->executable ? "executable" : "plain"; }
static const char *layout(const Entry *e) { return e->verbatim ? "verbatim" : "canonical"; }

static void file_info(const Snapshot *s, const Entry *e) {
    if (!e) { fputs("null", stdout); return; }
    printf("{\"role\":\"%s\",\"mode\":\"%s\",\"key\":\"%s\"", role(e), mode(e), e->key);
    if (e->source) {
        printf(",\"layout\":\"%s\",\"members\":[", layout(e));
        for (size_t i = 0; i < e->member_count; i++)
            printf("%s\"%s\"", i ? "," : "", s->members[e->first_member + i]->id);
        putchar(']');
    }
    putchar('}');
}

static void file_change(const Snapshot *left, const Entry *a, const Snapshot *right,
                        const Entry *b, int code, int json) {
    const Entry *e = b ? b : a;
    if (!json) {
        printf("%s %s ", symbol(code), role(e));
        quote(e->path);
        if (!a || !b) {
            puts(e->executable ? " executable" : "");
            return;
        }
        if (code & ROLE) printf(" role %s -> %s", role(a), role(b));
        if (code & MODE) printf(" mode %s -> %s", mode(a), mode(b));
        if (code & MEMBERS) fputs(" members", stdout);
        if (code & LAYOUT) {
            fputs(" layout", stdout);
            if (a->verbatim != b->verbatim) printf(" %s -> %s", layout(a), layout(b));
        }
        if (code & BYTES) fputs(" bytes", stdout);
        putchar('\n');
        return;
    }
    printf("{\"change\":\"%s\",\"path\":", change(code));
    quote(e->path);
    fputs(",\"before\":", stdout);
    file_info(left, a);
    fputs(",\"after\":", stdout);
    file_info(right, b);
    fputs(",\"changes\":[", stdout);
    const char *fields[] = {"role", "mode", "members", "layout", "bytes"};
    int comma = 0;
    for (int i = 0; i < 5; i++) {
        if (!(code & (1 << i))) continue;
        printf("%s\"%s\"", comma ? "," : "", fields[i]);
        comma = 1;
    }
    fputs("]}", stdout);
}

void compare_snapshots(Snapshot *left, Snapshot *right, int json) {
    Steps graph = {0}, files = {0};
    // A shared root was still fully verified. Finish both passes before
    // emitting anything, including the JSON header.
    if (left != right) {
        Bytes program = {0}, map = {0};
        definitions(&program, left);
        definitions(&program, right);
        compare(&program, left->def_count, right->def_count, 15, &graph);
        paths(&map, left);
        paths(&map, right);
        compare(&map, left->file_count, right->file_count, 31, &files);
    }
    if (json) printf("{\"before\":\"%s\",\"after\":\"%s\",\"definitions\":[", left->key, right->key);
    size_t i = 0, j = 0;
    int comma = 0;
    for (size_t k = 0; k < graph.count; k++) {
        int code = graph.step[k];
        const Definition *a = code == ADD ? NULL : &left->defs[i++];
        const Definition *b = code == REMOVE ? NULL : &right->defs[j++];
        if (!code) continue;
        if (json && comma) putchar(',');
        definition_change(a, b, code, json);
        comma = 1;
    }
    if (json) fputs("],\"files\":[", stdout);
    i = j = comma = 0;
    for (size_t k = 0; k < files.count; k++) {
        int code = files.step[k];
        const Entry *a = code == ADD ? NULL : &left->files[i++];
        const Entry *b = code == REMOVE ? NULL : &right->files[j++];
        if (!code) continue;
        if (json && comma) putchar(',');
        file_change(left, a, right, b, code, json);
        comma = 1;
    }
    if (json) puts("]}");
    if (fflush(stdout) || ferror(stdout)) io_error("write comparison");
}
