// Wire format for the immutable records in docs/repository.md.
// graph.apace owns the source grammar, binding checks and canonical part bytes.
#define _POSIX_C_SOURCE 200809L
#include "snapshot.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char scratch[MAX_BYTES + 1];
static const char header[] = "(apace 0)\n";
static const char *const fn_parts[] = {"label", "export", "contract", "body", NULL};
static const char *const type_parts[] = {"label", "shape", NULL};

// A terminating zero is for parsing convenience only. Binary contents always
// travel with their byte count and never through the record parser.
void append(Bytes *b, const char *p, size_t n) {
    if (n > MAX_BYTES - b->n) fail("snapshot record exceeds capacity");
    if (!b->p || b->n + n + 1 > b->cap) {
        b->cap = 2 * (b->n + n + 1);
        char *expanded = realloc(b->p, b->cap);
        if (!expanded) io_error("allocate snapshot data");
        b->p = expanded;
    }
    if (n) memcpy(b->p + b->n, p, n);
    b->n += n;
    b->p[b->n] = 0;
}

static void text(Bytes *b, const char *s) { append(b, s, strlen(s)); }
static void add(Bytes *b, Bytes other) { append(b, other.p, other.n); }
static int equal(Bytes a, Bytes b) {
    return a.n == b.n && (!a.n || !memcmp(a.p, b.p, a.n));
}

static int by_id(const void *a, const void *b) {
    return strcmp(((const Definition *)a)->id, ((const Definition *)b)->id);
}
static int by_path(const void *a, const void *b) {
    return strcmp(((const Entry *)a)->path, ((const Entry *)b)->path);
}

static void check_path(const Entry *files, size_t i) {
    const char *path = files[i].path;
    validate_path(path);
    if (i && strcmp(files[i - 1].path, path) >= 0) fail("duplicate or unordered path");
    for (size_t j = 0; j < i; j++) {
        size_t n = strlen(files[j].path);
        if (!strncmp(files[j].path, path, n) && path[n] == '/')
            fail("file is also a directory");
    }
}

static Bytes project(const Snapshot *s) {
    Bytes input = {0}, out = {0};
    for (size_t i = 0; i < s->file_count; i++) {
        if (!s->files[i].source) continue;
        Bytes src = s->files[i].contents;
        if (src.n >= SOURCE_MAX - input.n) fail("managed source exceeds 1 MiB");
        if (!src.n || memchr(src.p, 0, src.n)) fail("empty source or embedded zero");
        add(&input, src);
        append(&input, "", 1);
    }
    out.p = calloc(PROJECTION_MAX + 1, 1);
    if (!out.p) io_error("allocate projection");
    out.n = project_source(input.p, input.n, out.p);
    free(input.p);
    return out;
}

static int take(const char **cursor, const char *prefix) {
    size_t n = strlen(prefix);
    if (strncmp(*cursor, prefix, n)) return 0;
    *cursor += n;
    return 1;
}

static void expect(const char **cursor, const char *prefix) {
    if (!take(cursor, prefix)) fail("malformed snapshot record");
}

static void finish(const char *p) {
    expect(&p, ")\n");
    if (*p) fail("trailing data in snapshot record");
}

static int digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static void read_id(const char **cursor, char *id) {
    const char *p = *cursor;
    if (*p != '@') fail("expected definition ID");
    for (int i = 1; i < ID_LEN; i++)
        if (digit(p[i]) < 0) fail("invalid definition ID");
    memcpy(id, p, ID_LEN);
    id[ID_LEN] = 0;
    *cursor += ID_LEN;
}

// Read one framed field. The store validates the full key before any lookup.
static void read_key(const char **cursor, Key key) {
    const char *start = *cursor, *p = start;
    while (*p >= '0' && *p <= '9' && p - start < 8) p++;
    expect(&p, " h");
    for (int i = 0; i < 64; i++) if (digit(*p++) < 0) fail("invalid object reference");
    memcpy(key, start, (size_t)(p - start));
    key[p - start] = 0;
    *cursor = p;
}

static void path_atom(Bytes *map, const char *path) {
    static const char hex[] = "0123456789abcdef";
    text(map, "p");
    while (*path) {
        unsigned char c = (unsigned char)*path++;
        char pair[] = { hex[c >> 4], hex[c & 15] };
        append(map, pair, 2);
    }
}

static char *read_path(const char **cursor) {
    char path[PATH_LIMIT + 1];
    size_t n = 0;
    expect(cursor, "p");
    const char *p = *cursor;
    while (*p != ' ') {
        if (n == PATH_LIMIT || digit(*p) < 0 || digit(p[1]) < 0) fail("invalid path encoding");
        int c = 16 * digit(*p) + digit(p[1]);
        if (!c) fail("zero in path");
        path[n++] = (char)c;
        p += 2;
    }
    path[n] = 0;
    *cursor = p;
    char *copy = strdup(path);
    if (!copy) io_error("copy path");
    return copy;
}

// Canonical source and its projection differ only at part boundaries.
// A projection has the head, each complete part, and the closing ')' on
// separate lines. It preserves the exact boundaries for comparison on load.
static void begin_def(Definition *d, int fn) {
    text(&d->text, fn ? "(fn " : "(type ");
    text(&d->text, d->id);
    add(&d->projection, d->text);
    text(&d->projection, "\n");
}

static void part(Definition *d, const char *p, size_t n) {
    if (n < 3 || p[0] != '(' || p[n - 2] != ')' || p[n - 1] != '\n' ||
        memchr(p, '\n', n - 1)) fail("invalid source part");
    text(&d->text, " ");
    append(&d->text, p, n - 1);
    append(&d->projection, p, n);
}

static void end_def(Definition *d) {
    text(&d->text, ")\n");
    text(&d->projection, ")\n");
}

static void save_definition(int dir, const char **cursor, Definition *d) {
    int fn = take(cursor, "(fn ");
    if (!fn) expect(cursor, "(type ");
    read_id(cursor, d->id);
    expect(cursor, "\n");
    begin_def(d, fn);
    Bytes record = {0};
    text(&record, fn ? "(definition 0 fn" : "(definition 0 type");
    for (const char *const *tag = fn ? fn_parts : type_parts; *tag; tag++) {
        const char *end = strchr(*cursor, '\n');
        if (!end) fail("incomplete source projection");
        size_t n = (size_t)(end + 1 - *cursor);
        part(d, *cursor, n);
        Key key;
        save_object(dir, *cursor, n, key);
        *cursor = end + 1;
        text(&record, " ("); text(&record, *tag); text(&record, " ");
        text(&record, key); text(&record, ")");
    }
    expect(cursor, ")\n");
    end_def(d);
    text(&record, ")\n");
    save_object(dir, record.p, record.n, d->key);
    free(record.p);
}

static void construct(int dir, Snapshot *s) {
    Bytes projection = project(s), map = {0}, graph = {0}, root = {0};
    const char *cursor = projection.p;
    text(&map, "(files 0");
    for (size_t i = 0; i < s->file_count; i++) {
        const Entry *file = &s->files[i];
        text(&map, file->source ? " (source " : " (file ");
        path_atom(&map, file->path);
        Key key;
        if (!file->source) {
            text(&map, file->executable ? " executable " : " plain ");
            save_object(dir, file->contents.p, file->contents.n, key);
            text(&map, key);
        } else {
            expect(&cursor, header);
            Bytes rendered = {0};
            text(&rendered, header);
            text(&map, " (members");
            while (!strncmp(cursor, "(fn ", 4) || !strncmp(cursor, "(type ", 6)) {
                if (s->def_count == DEF_LIMIT) fail("too many definitions");
                Definition *d = &s->defs[s->def_count++];
                save_definition(dir, &cursor, d);
                add(&rendered, d->text);
                text(&map, " "); text(&map, d->id);
            }
            if (equal(rendered, file->contents)) text(&map, ") canonical");
            else {
                save_object(dir, file->contents.p, file->contents.n, key);
                text(&map, ") (verbatim "); text(&map, key); text(&map, ")");
            }
            free(rendered.p);
        }
        text(&map, ")");
    }
    if (*cursor) fail("extra source in projection");
    free(projection.p);
    text(&map, ")\n");
    qsort(s->defs, s->def_count, sizeof *s->defs, by_id);
    text(&graph, "(graph 0 (apace 0)");
    for (size_t i = 0; i < s->def_count; i++) {
        text(&graph, " ("); text(&graph, s->defs[i].id); text(&graph, " ");
        text(&graph, s->defs[i].key); text(&graph, ")");
    }
    text(&graph, ")\n");
    Key g, f;
    save_object(dir, graph.p, graph.n, g);
    save_object(dir, map.p, map.n, f);
    text(&root, "(snapshot 0 (graph "); text(&root, g);
    text(&root, ") (files "); text(&root, f); text(&root, "))\n");
    save_object(dir, root.p, root.n, s->key);
    free(graph.p); free(map.p); free(root.p);
}

static Bytes record(int dir, const char *key, size_t limit) {
    size_t n = load_object(dir, key, scratch);
    if (n > limit || memchr(scratch, 0, n)) fail("invalid record size or embedded zero");
    Bytes copy = {0};
    append(&copy, scratch, n);
    return copy;
}

static void load_graph(int dir, const char *key, Snapshot *s) {
    Bytes graph = record(dir, key, DEF_LIMIT * 128);
    const char *p = graph.p;
    size_t remaining = PROJECTION_MAX;
    expect(&p, "(graph 0 (apace 0)");
    while (take(&p, " (")) {
        if (s->def_count == DEF_LIMIT) fail("too many definitions");
        Definition *d = &s->defs[s->def_count];
        read_id(&p, d->id);
        if (s->def_count && by_id(d - 1, d) >= 0) fail("duplicate or unordered definition");
        s->def_count++;
        expect(&p, " "); read_key(&p, d->key); expect(&p, ")");
        Bytes def = record(dir, d->key, 512);
        const char *q = def.p;
        expect(&q, "(definition 0 ");
        int fn = take(&q, "fn");
        if (!fn) expect(&q, "type");
        d->fn = fn;
        begin_def(d, fn);
        const char *const *tags = fn ? fn_parts : type_parts;
        for (size_t i = 0; tags[i]; i++) {
            const char *tag = tags[i];
            expect(&q, " ("); expect(&q, tag); expect(&q, " ");
            read_key(&q, d->parts[i]); expect(&q, ")");
            size_t n = load_object(dir, d->parts[i], scratch);
            if (n > remaining || memchr(scratch, 0, n)) fail("invalid source part");
            remaining -= n;
            part(d, scratch, n);
            if (i == 0) {
                // The graph reader also checks the label's syntax on replay.
                if (n <= 9 || n - 9 >= sizeof d->label || memcmp(scratch, "(label ", 7))
                    fail("invalid label part");
                memcpy(d->label, scratch + 7, n - 9);
                d->label[n - 9] = 0;
            }
        }
        finish(q);
        end_def(d);
        free(def.p);
    }
    finish(p);
    free(graph.p);
}

static void load_files(int dir, const char *key, Snapshot *s, int checkout) {
    size_t member_count = 0;
    Bytes map = record(dir, key, MAX_BYTES), expected = {0};
    const char *p = map.p;
    size_t remaining = PROJECT_LIMIT;
    expect(&p, "(files 0");
    while (take(&p, " (")) {
        if (s->file_count == FILE_LIMIT) fail("too many files");
        Entry *e = &s->files[s->file_count];
        e->source = take(&p, "source ");
        if (!e->source) expect(&p, "file ");
        e->path = read_path(&p);
        check_path(s->files, s->file_count++);
        if (e->source) {
            e->first_member = member_count;
            Bytes rendered = {0};
            text(&rendered, header);
            text(&expected, header);
            expect(&p, " (members");
            while (take(&p, " ")) {
                Definition target;
                read_id(&p, target.id);
                Definition *d = bsearch(&target, s->defs, s->def_count, sizeof *s->defs, by_id);
                if (!d || d->assigned) fail("unknown or repeated source member");
                d->assigned = 1;
                s->members[member_count++] = d;
                e->member_count++;
                add(&rendered, d->text);
                add(&expected, d->projection);
            }
            expect(&p, ") ");
            if (take(&p, "canonical")) e->contents = rendered;
            else {
                e->verbatim = 1;
                expect(&p, "(verbatim "); read_key(&p, e->key); expect(&p, ")");
                e->contents = record(dir, e->key, SOURCE_MAX);
                if (equal(e->contents, rendered)) fail("redundant verbatim layout");
                free(rendered.p);
            }
            if (e->contents.n > remaining) fail("snapshot exceeds project capacity");
            remaining -= e->contents.n;
        } else {
            e->executable = take(&p, " executable ");
            if (!e->executable) expect(&p, " plain ");
            read_key(&p, e->key);
            size_t n = load_object(dir, e->key, scratch);
            if (n > remaining) fail("snapshot exceeds project capacity");
            if (checkout) append(&e->contents, scratch, n);
            remaining -= n;
        }
        expect(&p, ")");
    }
    finish(p);
    free(map.p);
    for (size_t i = 0; i < s->def_count; i++)
        if (!s->defs[i].assigned) fail("unplaced definition");

    // Re-parse every recovered presentation together. This checks references,
    // member order, canonical parts and verbatim layouts against the graph.
    Bytes actual = project(s);
    if (!equal(expected, actual)) fail("source presentation disagrees with graph");
    free(actual.p); free(expected.p);
}

static void reconstruct(int dir, const char *key, Snapshot *s, int checkout) {
    Bytes root = record(dir, key, 256);
    const char *p = root.p;
    Key graph, map;
    expect(&p, "(snapshot 0 (graph "); read_key(&p, graph);
    expect(&p, ") (files "); read_key(&p, map); expect(&p, ")");
    finish(p);
    free(root.p);
    load_graph(dir, graph, s);
    load_files(dir, map, s, checkout);
    strcpy(s->key, key); // validated by load_object
}

static Snapshot *allocate_snapshot(void) {
    Snapshot *s = calloc(1, sizeof *s);
    if (!s) io_error("allocate snapshot");
    return s;
}

static void release(Snapshot *s) {
    for (size_t i = 0; i < s->file_count; i++) {
        free(s->files[i].contents.p);
        free(s->files[i].path);
    }
    for (size_t i = 0; i < s->def_count; i++) {
        free(s->defs[i].text.p);
        free(s->defs[i].projection.p);
    }
    free(s);
}

void snapshot_command(int argc, char **argv) {
    const char *op = argv[0];
    int create = !strcmp(op, "snapshot");
    int checkout = !strcmp(op, "checkout");
    int dir = objects(argv[1], create);
    Snapshot *s = allocate_snapshot();
    if (create) {
        for (int i = 3; i < argc; i += 2) {
            if (s->file_count == FILE_LIMIT) fail("too many files");
            Entry *e = &s->files[s->file_count++];
            e->source = !strcmp(argv[i], "--source");
            if (!e->source && strcmp(argv[i], "--file")) fail("expected --source or --file");
            e->path = strdup(argv[i + 1]);
            if (!e->path) io_error("copy path");
        }
        qsort(s->files, s->file_count, sizeof *s->files, by_path);
        for (size_t i = 0; i < s->file_count; i++) check_path(s->files, i);
        read_inputs(dir, argv[2], s->files, s->file_count);
        construct(dir, s);
    } else {
        reconstruct(dir, argv[2], s, checkout);
    }
    if (!strcmp(op, "diff")) {
        Snapshot *after = s;
        if (strcmp(argv[2], argv[3])) {
            after = allocate_snapshot();
            reconstruct(dir, argv[3], after, 0);
        }
        compare_snapshots(s, after, argc == 5);
        if (after != s) release(after);
    } else if (checkout) {
        materialize(dir, argv[3], s->files, s->file_count);
    } else if (!strcmp(op, "program")) {
        send_all(STDOUT_FILENO, header, sizeof header - 1);
        for (size_t i = 0; i < s->def_count; i++)
            send_all(STDOUT_FILENO, s->defs[i].text.p, s->defs[i].text.n);
    } else {
        send_all(STDOUT_FILENO, s->key, strlen(s->key));
        send_all(STDOUT_FILENO, "\n", 1);
    }
    close(dir);
    release(s);
}
