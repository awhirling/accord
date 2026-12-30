// Local checkpoint history. The catalog lists immutable revision and
// unchanged records in commit order. Replay checks every transition with
// the same Apace decision used to prepare a new publication.
#define _POSIX_C_SOURCE 200809L
#include "verification.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { BAD_TARGET, START, EDIT, RESTORE, UNCHANGED, RETRY, CONFLICT, STALE,
       DIFFERENT_KIND, RETIRED };
static const char *const actions[] = {NULL, "start", "edit", "restore"};

typedef struct {
    Id event, author;
    Key parent, snapshot, target, note, key;
    int action, unchanged;
} EntryRecord;

typedef struct {
    EntryRecord *events, *head;
    Verification *verification;
    size_t count, revisions, reused;
    Identity *ids;
    size_t id_count;
} History;

static char scratch[MAX_BYTES + 1];

static const EntryRecord *by_event(const History *h, const char *id) {
    for (size_t i = h->count; i; i--)
        if (!strcmp(h->events[i - 1].event, id)) return &h->events[i - 1];
    return NULL;
}

static const EntryRecord *by_revision(const History *h, const char *key) {
    for (size_t i = h->count; i; i--) {
        const EntryRecord *e = &h->events[i - 1];
        if (!e->unchanged && !strcmp(e->key, key)) return e;
    }
    return NULL;
}

// Project and event select the binding. The complete caller input is four
// zero-padded slots and an operation byte. Restore supplies an ancestor key
// instead of choosing its own snapshot. The caller is the local store owner,
// with author ID recorded separately for attribution.
typedef struct {
    Key parent, operand, author, note;
    unsigned char restore;
} Request;

typedef struct {
    Request request, original;
    Key head, previous, target_snapshot;
    unsigned char definitions[DEF_LIMIT][2];
} Decision;
_Static_assert(sizeof(Request) == 301 && offsetof(Decision, definitions) == 827 &&
               sizeof(Decision) == 2875, "history.apace input layout");

static void pack(Request *r, const EntryRecord *e) {
    strcpy(r->parent, e->parent);
    strcpy(r->operand, *e->target ? e->target : e->snapshot);
    strcpy(r->author, e->author);
    strcpy(r->note, e->note);
    r->restore = *e->target != 0;
}

static int compare_ids(const void *x, const void *y) {
    return strcmp(((const Identity *)x)->id, ((const Identity *)y)->id);
}

// Keep each ID's original kind and last appearance, including across
// deletions. Apace decides when an absent ID may return.
static void identities(History *h, const Snapshot *s, Decision *d) {
    size_t length = h->id_count + s->def_count;
    if (!length) return;
    Identity *ids = realloc(h->ids, length * sizeof *ids);
    if (!ids) io_error("allocate definition history");
    h->ids = ids;
    size_t sorted = h->id_count;
    for (size_t i = 0; i < s->def_count; i++) {
        const Definition *def = &s->defs[i];
        Identity lookup;
        strcpy(lookup.id, def->id);
        Identity *id = bsearch(&lookup, ids, sorted, sizeof *ids, compare_ids);
        unsigned char kind = def->fn ? 1 : 2;
        if (id) {
            d->definitions[i][0] = id->kind + (id->last == h->revisions ? 0 : 2);
        } else {
            id = &ids[h->id_count++];
            memset(id, 0, sizeof *id);
            strcpy(id->id, def->id);
            id->kind = kind;
        }
        id->last = h->revisions + 1;
        d->definitions[i][1] = kind;
    }
    if (sorted != h->id_count) qsort(ids, h->id_count, sizeof *ids, compare_ids);
}

static int decide(const Decision *d, size_t count) {
    int code = history_decision(d, offsetof(Decision, definitions) + 2 * count);
    switch (code) {
    case START: case EDIT: case RESTORE: case UNCHANGED: case RETRY: return code;
    case BAD_TARGET: fail("restore requires an earlier revision in this history");
    case CONFLICT: fail("event already belongs to a different request");
    case STALE: fail("stale parent revision");
    case DIFFERENT_KIND: fail("definition kind changed in checkpoint history");
    case RETIRED: fail("retired definition ID requires an ancestor restore");
    default: fail("invalid checkpoint decision");
    }
}

// Each history is private to one attempt. A conflict or failed commit
// discards its tentative state, including any new identity reservations.
static const EntryRecord *transition(int dir, History *h, EntryRecord *e, int replay) {
    Decision d = {0};
    pack(&d.request, e);
    const EntryRecord *prior = by_event(h, e->event);
    if (prior) pack(&d.original, prior);
    if (h->head) {
        strcpy(d.head, h->head->key);
        strcpy(d.previous, h->head->snapshot);
    }
    if (*e->target) {
        const EntryRecord *target = by_revision(h, e->target);
        if (target) strcpy(d.target_snapshot, target->snapshot);
    }
    // A known event takes precedence over a changed head. No new objects
    // or candidate reads are needed to return a verified original receipt.
    int result = decide(&d, 0);
    if (result == RETRY) {
        if (replay || !prior) fail("duplicate checkpoint event");
        return prior;
    }
    if (*e->target) {
        if (replay && strcmp(e->snapshot, d.target_snapshot)) fail("restore snapshot mismatch");
        strcpy(e->snapshot, d.target_snapshot);
    }
    int action = result == UNCHANGED ? (*e->target ? RESTORE : EDIT) : result;
    if (replay && (e->action != action || e->unchanged != (result == UNCHANGED)))
        fail("checkpoint action disagrees with history");
    e->action = action;
    e->unchanged = result == UNCHANGED;
    if (!e->unchanged) {
        track_reads(h->verification);
        Snapshot *s = read_snapshot(dir, e->snapshot);
        track_reads(NULL);
        identities(h, s, &d);
        if (s->def_count && decide(&d, s->def_count) != result) fail("inconsistent history response");
        release_snapshot(s);
    }
    return NULL;
}

static void parse_entry(const char *project, const char *key, EntryRecord *e, size_t n) {
    if (n > 512 || memchr(scratch, 0, n)) fail("invalid checkpoint record");
    scratch[n] = 0;
    strcpy(e->key, key);
    const char *p = scratch;
    e->unchanged = take(&p, "(unchanged 0 ");
    if (!e->unchanged) expect(&p, "(revision 0 ");
    expect(&p, "(project "); expect(&p, project);
    expect(&p, ") (event "); read_id(&p, e->event);
    expect(&p, ") (parent ");
    if (!take(&p, "none")) read_key(&p, e->parent);
    expect(&p, ") (snapshot "); read_key(&p, e->snapshot);
    expect(&p, ") (author "); read_id(&p, e->author);
    expect(&p, ") ");
    if (take(&p, "(start)")) e->action = START;
    else if (take(&p, "(edit)")) e->action = EDIT;
    else {
        expect(&p, "(restore "); read_key(&p, e->target); expect(&p, ")");
        e->action = RESTORE;
    }
    expect(&p, " (checkpoint "); read_key(&p, e->note); expect(&p, ")");
    finish(p);
}

static void save_entry(int dir, const char *project, EntryRecord *e) {
    char line[513];
    int n = snprintf(line, sizeof line,
        "(%s 0 (project %s) (event %s) (parent %s) (snapshot %s) (author %s) (%s%s%s) (checkpoint %s))\n",
        e->unchanged ? "unchanged" : "revision", project, e->event,
        *e->parent ? e->parent : "none", e->snapshot, e->author, actions[e->action],
        *e->target ? " " : "", e->target, e->note);
    if (n < 0 || (size_t)n >= sizeof line) fail("checkpoint record exceeds capacity");
    save_object(dir, line, (size_t)n, e->key);
}

typedef struct {
    const char *project;
    EntryRecord *next;
} Decoder;

static void decode(void *context, const char *key, const char *bytes, size_t n) {
    Decoder *decoder = context;
    if (n > 512) fail("invalid checkpoint record");
    memcpy(scratch, bytes, n);
    parse_entry(decoder->project, key, decoder->next++, n);
}

static History read_history(int dir, const char *project, const Catalog *c, Verification *v, int full) {
    History h = {.verification = v};
    h.events = calloc(c->count + 1, sizeof *h.events);
    if (!h.events) io_error("allocate checkpoint history");
    Decoder decoder = {project, h.events};
    if (!full)
        h.reused = verification_resume(v, dir, c, &h.ids, &h.id_count, decode, &decoder);
    // Even a reused prefix gets its event bindings and head directly from
    // the verified records in this catalog. Only the suffix needs decisions.
    for (size_t i = 0; i < c->count; i++) {
        EntryRecord *e = &h.events[i];
        if (i >= h.reused) {
            // A later batch can invalidate an already decoded partial prefix.
            memset(e, 0, sizeof *e);
            size_t n = load_object(dir, c->keys[i], scratch, "checkpoint record");
            parse_entry(project, c->keys[i], e, n);
            load_object(dir, e->note, scratch, "checkpoint note");
            verification_track(v, e->note);
            transition(dir, &h, e, 1);
        }
        if (!e->unchanged) {
            h.head = e;
            h.revisions++;
        }
        h.count++;
    }
    return h;
}

static void receipt(const EntryRecord *e, const char *head) {
    printf("{\"event\":\"%s\",\"status\":\"%s\",\"revision\":\"%s\",\"snapshot\":\"%s\",\"head\":\"%s\"}\n",
           e->event, e->unchanged ? "unchanged" : "committed", e->unchanged ? e->parent : e->key,
           e->snapshot, head);
}

static void show_log(const History *h) {
    int comma = 0;
    putchar('[');
    for (size_t i = h->count; i; i--) {
        const EntryRecord *e = &h->events[i - 1];
        if (e->unchanged) continue;
        printf("%s{\"revision\":\"%s\",\"parent\":\"%s\",\"snapshot\":\"%s\",\"action\":\"%s\","
               "\"event\":\"%s\",\"author\":\"%s\",\"note\":\"%s\"",
               comma ? ",\n" : "", e->key, *e->parent ? e->parent : "none",
               e->snapshot, actions[e->action], e->event, e->author, e->note);
        if (*e->target) printf(",\"target\":\"%s\"", e->target);
        putchar('}');
        comma = 1;
    }
    puts("]");
}

static void new_id(void) {
    unsigned char bytes[16];
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd < 0) io_error("open random source");
    if (capture(fd, bytes, sizeof bytes) != sizeof bytes) fail("incomplete random ID");
    close(fd);
    putchar('@');
    for (size_t i = 0; i < sizeof bytes; i++) printf("%02x", bytes[i]);
    putchar('\n');
}

static void id_arg(const char *arg, Id id) {
    read_id(&arg, id);
    if (*arg) fail("invalid ID");
}

static void key_arg(const char *arg, Key key) {
    read_key(&arg, key);
    if (*arg) fail("invalid key");
}

static const char *request_args(int argc, char **argv, EntryRecord *e) {
    const char *note = NULL;
    int parent = 0;
    key_arg(argv[3], !strcmp(argv[0], "restore") ? e->target : e->snapshot);
    for (int i = 4; i < argc; i += 2) {
        const char *arg = argv[i + 1];
        if (!strcmp(argv[i], "--parent") && !parent) {
            parent = 1;
            if (strcmp(arg, "none")) key_arg(arg, e->parent);
        } else if (!strcmp(argv[i], "--author") && !*e->author) id_arg(arg, e->author);
        else if (!strcmp(argv[i], "--event") && !*e->event) id_arg(arg, e->event);
        else if (!strcmp(argv[i], "--note") && !note) note = arg;
        else fail("unknown or repeated checkpoint option");
    }
    if (!parent || !*e->author || !*e->event) fail("expected --parent, --author and --event");
    return note;
}

static int publish(int dir, const char *project, const Catalog *c, History *h,
                   EntryRecord request, const Bytes *note) {
    Verification *v = h->verification;
    const EntryRecord *prior = transition(dir, h, &request, 0);
    if (prior) {
        if (h->reused < c->count) verification_save(v, c, NULL, h->ids, h->id_count);
        receipt(prior, h->head->key);
        return 1;
    }
    save_object(dir, note->p, note->n, request.note);
    interrupt_at("note");
    save_entry(dir, project, &request);
    interrupt_at("record");
    if (!commit_catalog(dir, project, c, request.key)) return 0;
    verification_track(v, request.note);
    verification_save(v, c, request.key, h->ids, h->id_count);
    receipt(&request, request.unchanged ? request.parent : request.key);
    return 1;
}

int history_command(int argc, char **argv) {
    const char *op = argv[0];
    int write = !strcmp(op, "checkpoint") || !strcmp(op, "restore");
    if (!strcmp(op, "id") && argc == 1) {
        new_id();
        if (fflush(stdout) || ferror(stdout)) io_error("write ID");
        return 1;
    }
    int verify = !strcmp(op, "verify-history");
    int full = verify && argc == 4 && !strcmp(argv[3], "--full");
    if (!(full || (verify && argc == 3) || (write && (argc == 10 || argc == 12)) ||
          (argc == 3 && (!strcmp(op, "head") || !strcmp(op, "log"))) ||
          (argc == 4 && (!strcmp(op, "resolve") || !strcmp(op, "receipt"))))) return 0;
    Id project;
    id_arg(argv[2], project);
    EntryRecord request = {0};
    Bytes note = {0};
    if (write) {
        const char *path = request_args(argc, argv, &request);
        size_t n = path ? input_bytes(path, scratch) : 0;
        append(&note, scratch, n);
        object_key(note.p, note.n, request.note);
    }
    int dir = write ? objects(argv[1], 0) : existing_objects(argv[1]);
    int done;
    do {
        Catalog c = dir < 0 ? (Catalog){0} : read_catalog(dir, project);
        Verification v;
        verification_open(&v, dir, project);
        hold_objects(dir);
        History h = read_history(dir, project, &c, &v, full);
        if (!write && h.reused < c.count) verification_save(&v, &c, NULL, h.ids, h.id_count);
        done = 1;
        if (write) done = publish(dir, project, &c, &h, request, &note);
        else if (verify) {
            printf("{\"head\":\"%s\",\"events\":%zu,\"revisions\":%zu,\"reused\":%zu,\"replayed\":%zu}\n",
                   h.head ? h.head->key : "none", h.count, h.revisions, h.reused, h.count - h.reused);
        } else if (!strcmp(op, "log")) show_log(&h);
        else if (!strcmp(op, "head")) puts(h.head ? h.head->key : "none");
        else if (!strcmp(op, "receipt")) {
            const EntryRecord *e = by_event(&h, argv[3]);
            if (!e) fail("unknown checkpoint event");
            receipt(e, h.head->key);
        } else {
            const EntryRecord *e = by_revision(&h, argv[3]);
            if (!e) fail("unknown checkpoint revision");
            puts(e->snapshot);
        }
        release_objects();
        verification_close(&v);
        free(h.ids);
        free(h.events);
        free_catalog(&c);
    } while (!done);
    free(note.p);
    if (dir >= 0) close(dir);
    if (fflush(stdout) || ferror(stdout)) io_error("write checkpoint response");
    return 1;
}
