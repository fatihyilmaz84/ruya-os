/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The saves of a game on RuyaOS: see ruya-saves.h. The format is docs/specs/08-saves.md, section
 * 2.2, and api/saves/ (its schema and the case files every reader of it must pass).
 *
 *     $XDG_DATA_HOME/saves/<game>/<slot>/slot.json        what the slot holds: read this first
 *                                        data-<n>         the bytes of write number n
 *                                        picture-<n>.png
 *                                        slot.json.tmp    only while a write runs
 *
 * One rule carries the promise "whole or not at all": a file that slot.json names is never written
 * to again, and slot.json is only ever replaced by rename(), after everything the new one names is
 * on the disk. What a cut write leaves is never named, so it is never read, and is swept later.
 *
 * The folder is not trusted: a link is never followed, only regular files are read, the size and
 * the SHA-256 are checked, and file names are made from the number n, never read from slot.json.
 */
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE /* openat, flock and O_NOFOLLOW with -std=c11 */
#endif
#include "ruya-saves.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define FORMAT 1
#define SLOT_JSON "slot.json"
#define SLOT_JSON_TMP "slot.json.tmp"
#define MAX_JSON_BYTES 65536
#define MAX_JSON_KEYS 64                 /* in one object */
#define MAX_NUMBER ((uint64_t)1 << 53)   /* the largest integer every JSON reader keeps exact */
#define MAX_PREVIOUS_STATE ((uint64_t)16 << 20) /* a bigger state keeps no previous one */
#define TITLE_CHARS 80
#define PROGRESS_CHARS 120
#define FILE_NAME 40 /* "picture-<20 digits>.png" */
#define OPEN_FOLDER (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

#define DIGITS "0123456789"
#define LOWER "abcdefghijklmnopqrstuvwxyz"
#define UPPER "ABCDEFGHIJKLMNOPQRSTUVWXYZ"

/* One write of a slot: "current" or "previous" in slot.json. A text that is not there is "". */
struct version {
    unsigned seen; /* which of the four required keys were there: ALL_SEEN when it can be used */
    uint64_t n, saved_at, size, play_seconds;
    int picture, autosave;
    char sha256[65];
    char title[4 * TITLE_CHARS + 1], progress[4 * PROGRESS_CHARS + 1];
    char compat[65], format_id[65];
};
enum { SEEN_N = 1, SEEN_SAVED_AT = 2, SEEN_SIZE = 4, SEEN_SHA256 = 8, ALL_SEEN = 15 };

struct slot_file {
    int has_format, has_current, has_previous;
    int bad; /* a key of ours has a value it cannot have */
    uint64_t format;
    char game_title[4 * TITLE_CHARS + 1], system[33];
    struct version current, previous;
};

struct ruya_saves {
    char base[PATH_MAX]; /* $XDG_DATA_HOME */
    char game[65];
    char game_title[4 * TITLE_CHARS + 1], system[33];
    char **accepts; /* NULL after the last */
};

/* The closed set of errors the header promises. No file handle left is no memory left: it passes, and
 * says nothing about the file. */
static int fault(int e)
{
    return e == ENOSPC || e == EDQUOT ? -ENOSPC : e == ENOMEM || e == EMFILE || e == ENFILE ? -ENOMEM : -EIO;
}

/* --- SHA-256 (FIPS 180-4) -------------------------------------------------------------------- */

struct sha256 {
    uint32_t h[8];
    uint64_t length;
    unsigned char block[64];
    size_t used;
};

static uint32_t ror(uint32_t x, int n)
{
    return x >> n | x << (32 - n);
}

static void sha256_block(struct sha256 *s, const unsigned char *p)
{
    static const uint32_t k[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    };
    uint32_t w[64], v[8];
    for (int i = 0; i < 16; i++)
        w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
    for (int i = 16; i < 64; i++)
        w[i] = w[i - 16] + w[i - 7] + (ror(w[i - 15], 7) ^ ror(w[i - 15], 18) ^ w[i - 15] >> 3) +
               (ror(w[i - 2], 17) ^ ror(w[i - 2], 19) ^ w[i - 2] >> 10);
    memcpy(v, s->h, sizeof v);
    for (int i = 0; i < 64; i++) {
        uint32_t a = v[0], e = v[4];
        uint32_t t1 = v[7] + (ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)) + ((e & v[5]) ^ (~e & v[6])) + k[i] + w[i];
        uint32_t t2 = (ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)) + ((a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2]));
        memmove(v + 1, v, 7 * sizeof v[0]);
        v[4] += t1;
        v[0] = t1 + t2;
    }
    for (int i = 0; i < 8; i++)
        s->h[i] += v[i];
}

static void sha256_init(struct sha256 *s)
{
    static const uint32_t h0[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    memset(s, 0, sizeof *s);
    memcpy(s->h, h0, sizeof h0);
}

static void sha256_add(struct sha256 *s, const void *data, size_t size)
{
    const unsigned char *p = data;
    s->length += size;
    while (size > 0) {
        size_t part = sizeof s->block - s->used;
        if (part > size)
            part = size;
        memcpy(s->block + s->used, p, part);
        s->used += part;
        p += part;
        size -= part;
        if (s->used == sizeof s->block) {
            sha256_block(s, s->block);
            s->used = 0;
        }
    }
}

static void sha256_hex(struct sha256 *s, char hex[65])
{
    uint64_t bits = s->length * 8;
    unsigned char end[72] = {0x80};
    size_t pad = (s->used < 56 ? 56 : 120) - s->used; /* the 0x80 and zeros; the length follows */
    for (int i = 0; i < 8; i++)
        end[pad + (size_t)i] = (unsigned char)(bits >> (56 - 8 * i));
    sha256_add(s, end, pad + 8);
    for (int i = 0; i < 8; i++)
        snprintf(hex + 8 * i, 9, "%08x", (unsigned)s->h[i]);
}

/* --- Names and texts ------------------------------------------------------------------------- */

/* 1 to `max` characters, all of them in `set`. */
static int only(const char *s, size_t max, const char *set)
{
    size_t len = strlen(s);
    return len >= 1 && len <= max && strspn(s, set) == len;
}

/* A folder's name (a game or a slot): never "", ".", ".." or a path. */
static int name_ok(const char *s, size_t max)
{
    return s && only(s, max, LOWER DIGITS "._-") && strchr("._-", s[0]) == NULL;
}

static int id_ok(const char *s) /* a compat or a format_id */
{
    return only(s, 64, LOWER UPPER DIGITS "._+-");
}

static int kind_ok(ruya_save_kind kind)
{
    return kind == RUYA_SAVE || kind == RUYA_STATE;
}

/* The next character of UTF-8 text, or -1 when it is not UTF-8. */
static int32_t utf8_next(const unsigned char **p, const unsigned char *end)
{
    static const int32_t least[] = {0, 0x80, 0x800, 0x10000};
    const unsigned char *q = *p;
    int more = *q < 0x80 ? 0 : *q >> 5 == 6 ? 1 : *q >> 4 == 14 ? 2 : *q >> 3 == 30 ? 3 : -1;
    int32_t c;
    if (more < 0 || end - q <= more)
        return -1;
    c = more ? *q & (0x3f >> more) : *q;
    for (int i = 1; i <= more; i++) {
        if ((q[i] & 0xc0) != 0x80)
            return -1;
        c = c << 6 | (q[i] & 0x3f);
    }
    if (c < least[more] || c > 0x10ffff || (c >= 0xd800 && c <= 0xdfff))
        return -1;
    *p = q + more + 1;
    return c;
}

static int in_ranges(int32_t c, const int32_t (*range)[2], size_t count)
{
    for (size_t i = 0; i < count; i++)
        if (c >= range[i][0] && c <= range[i][1])
            return 1;
    return 0;
}
#define IN(c, ranges) in_ranges(c, ranges, sizeof ranges / sizeof ranges[0])

/* A title or a progress: one plain line of at most `max` characters. It has no control, direction,
 * invisible or private use character, no markup and no link, and something to see. */
static int text_ok(const char *s, int max)
{
    static const int32_t refused[][2] = {
        {0, 0x1f}, {0x7f, 0x9f}, {0xad, 0xad}, {0x34f, 0x34f}, {0x61c, 0x61c}, {0x115f, 0x1160},
        {0x17b4, 0x17b5}, {0x180b, 0x180f}, {0x200b, 0x200b}, {0x200e, 0x200f}, {0x2028, 0x202e},
        {0x2060, 0x206f}, {0x3164, 0x3164}, {0xe000, 0xf8ff}, {0xfdd0, 0xfdef}, {0xfeff, 0xfeff},
        {0xffa0, 0xffa0}, {0xfff0, 0xfffb}, {0x13430, 0x1343f}, {0x1bca0, 0x1bca3},
        {0x1d173, 0x1d17a}, {0xe0000, 0xe00ff}, {0xe01f0, 0xe0fff}, {0xf0000, 0x10ffff}};
    static const int32_t blank[][2] = {{0x20, 0x20}, {0xa0, 0xa0}, {0x1680, 0x1680}, {0x2000, 0x200d},
                                       {0x202f, 0x202f}, {0x205f, 0x205f}, {0x2800, 0x2800},
                                       {0x3000, 0x3000}, {0xfe00, 0xfe0f}, {0xfffc, 0xfffc},
                                       {0x13441, 0x13442}, {0x1d159, 0x1d159}, {0xe0100, 0xe01ef}};
    const unsigned char *p = (const unsigned char *)s, *end = p + strlen(s);
    int count = 0, visible = 0;
    if (strstr(s, "://"))
        return 0;
    while (p < end) {
        int markup = p[0] == '<' && p[1] && strchr(LOWER UPPER "/!", p[1]);
        int32_t c = utf8_next(&p, end);
        if (c < 0 || markup || (c & 0xfffe) == 0xfffe || IN(c, refused) || ++count > max)
            return 0;
        visible |= !IN(c, blank);
    }
    return visible;
}

/* --- Reading slot.json: a strict reader of JSON, for this one file ----------------------------- */

struct value {
    enum { NUMBER, STRING, TRUE_OR_FALSE, NULL_VALUE, OBJECT, ARRAY } type;
    uint64_t number; /* a number, or 0 and 1 for false and true */
    char text[4 * PROGRESS_CHARS + 1];
    int cut; /* the text is longer than any of ours may be: `text` is "" */
};

struct json {
    const unsigned char *p, *end;
    struct slot_file *file;
};

static int is(const char *a, const char *b)
{
    return a && strcmp(a, b) == 0;
}

/* Keeps a text that follows the rules. One that does not is left out: a title is never a reason to
 * lose a save. */
static int keep_text(char *out, const struct value *v, int max)
{
    if (v->type == STRING && !v->cut && text_ok(v->text, max))
        strcpy(out, v->text); /* it has room for 4 bytes of each of the `max` characters */
    return v->type == STRING;
}

/* One key and its value. `section` is the object it is in, NULL for the outer one. Unknown keys are
 * ignored. */
static void member(struct slot_file *f, const char *section, const char *key, const struct value *v)
{
    struct version *g = is(section, "current") ? &f->current : is(section, "previous") ? &f->previous : NULL;
    int number = v->type == NUMBER, yes_no = v->type == TRUE_OR_FALSE, string = v->type == STRING, ok = 1;
    if (!section && is(key, "format")) {
        f->has_format = ok = number;
        f->format = v->number;
    } else if (!section && is(key, "current")) {
        f->has_current = ok = v->type == OBJECT;
    } else if (!section && is(key, "previous")) {
        f->has_previous = ok = v->type == OBJECT;
    } else if (!section && is(key, "game")) {
        ok = v->type == OBJECT;
    } else if (is(section, "game") && is(key, "title")) {
        ok = keep_text(f->game_title, v, TITLE_CHARS);
    } else if (is(section, "game") && is(key, "system")) {
        if ((ok = string && only(v->text, 32, LOWER DIGITS "_")))
            strcpy(f->system, v->text);
    } else if (!g) {
        return;
    } else if (is(key, "n")) {
        ok = number;
        g->n = v->number;
        g->seen |= SEEN_N;
    } else if (is(key, "saved_at")) {
        ok = number;
        g->saved_at = v->number;
        g->seen |= SEEN_SAVED_AT;
    } else if (is(key, "size")) {
        ok = number;
        g->size = v->number;
        g->seen |= SEEN_SIZE;
    } else if (is(key, "sha256")) {
        if ((ok = string && strlen(v->text) == 64 && only(v->text, 64, DIGITS "abcdef")))
            strcpy(g->sha256, v->text);
        g->seen |= SEEN_SHA256;
    } else if (is(key, "play_seconds")) {
        ok = number;
        g->play_seconds = v->number;
    } else if (is(key, "picture")) {
        ok = yes_no;
        g->picture = (int)v->number;
    } else if (is(key, "auto")) {
        ok = yes_no;
        g->autosave = (int)v->number;
    } else if (is(key, "title")) {
        ok = keep_text(g->title, v, TITLE_CHARS);
    } else if (is(key, "progress")) {
        ok = keep_text(g->progress, v, PROGRESS_CHARS);
    } else if (is(key, "compat")) {
        if ((ok = string && id_ok(v->text)))
            strcpy(g->compat, v->text);
    } else if (is(key, "format_id")) {
        if ((ok = string && id_ok(v->text)))
            strcpy(g->format_id, v->text);
    }
    if (!ok)
        f->bad = 1;
}

/* Skips white space; the next byte, or -1 at the end. */
static int json_peek(struct json *j)
{
    while (j->p < j->end && strchr(" \t\r\n", *j->p) && *j->p)
        j->p++;
    return j->p < j->end ? *j->p : -1;
}

static int32_t json_hex4(struct json *j)
{
    int32_t c = 0;
    for (int i = 0; i < 4; i++, j->p++) {
        const char *hex = DIGITS "abcdefABCDEF", *at;
        if (j->p >= j->end || !*j->p || !(at = strchr(hex, *j->p)))
            return -1;
        c = c << 4 | (int32_t)(at - hex > 15 ? at - hex - 6 : at - hex);
    }
    return c;
}

/* The character of an escape, at its backslash; -1 when it is none. */
static int32_t json_escape(struct json *j)
{
    static const char from[] = "\"\\/bfnrt", to[] = "\"\\/\b\f\n\r\t";
    const char *at;
    int32_t c, low;
    if (j->end - j->p < 2)
        return -1;
    c = j->p[1];
    j->p += 2;
    if (c != 'u')
        return c && (at = strchr(from, c)) ? to[at - from] : -1;
    c = json_hex4(j);
    if (c < 0xd800 || c > 0xdfff)
        return c;
    if (c > 0xdbff || j->end - j->p < 6 || j->p[0] != '\\' || j->p[1] != 'u')
        return -1;
    j->p += 2;
    low = json_hex4(j);
    return low >= 0xdc00 && low <= 0xdfff ? 0x10000 + ((c - 0xd800) << 10) + (low - 0xdc00) : -1;
}

/* A string, at its quote. 0, 1 when it needs more than `cap` (`out` is "" then), -1 when it is not
 * one. */
static int json_string(struct json *j, char *out, size_t cap)
{
    size_t len = 0;
    j->p++;
    for (;;) {
        char b[4];
        size_t n;
        int32_t c;
        if (j->p >= j->end || *j->p < 0x20)
            return -1;
        if (*j->p == '"')
            break;
        c = *j->p == '\\' ? json_escape(j) : utf8_next(&j->p, j->end);
        if (c < 0)
            return -1;
        n = c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
        for (size_t i = n - 1; i > 0; i--, c >>= 6)
            b[i] = (char)(0x80 | (c & 0x3f));
        b[0] = (char)(n == 1 ? c : (0xf00 >> n & 0xff) | c);
        /* \u0000 would end a C string. The byte 0xff stands for it: UTF-8 has none, so no other key is the
         * same and no text or id of ours takes it. */
        if (n == 1 && c == 0)
            b[0] = (char)0xff;
        if (len + n < cap)
            memcpy(out + len, b, n);
        len += n;
    }
    j->p++;
    out[len < cap ? len : 0] = '\0';
    return len >= cap;
}

static int json_members(struct json *j, const char *section, int depth);

/* The value of `key` (NULL in an array). -1 when it is none, or an object or array too deep. */
static int json_value(struct json *j, const char *section, const char *key, int depth)
{
    static const char *const word[] = {"false", "true", "null"};
    struct value v = {0};
    int c = json_peek(j);
    if (c == '{' || c == '[') {
        v.type = c == '{' ? OBJECT : ARRAY;
        if (key)
            member(j->file, section, key, &v);
        return depth < 2 ? json_members(j, key ? key : "", depth + 1) : -1;
    }
    if (c == '"') {
        v.type = STRING;
        if ((v.cut = json_string(j, v.text, sizeof v.text)) < 0)
            return -1;
    } else if (c >= '0' && c <= '9') { /* only whole numbers from 0 to 2^53: no sign, point or exponent */
        const unsigned char *start = j->p;
        v.type = NUMBER;
        for (; j->p < j->end && *j->p >= '0' && *j->p <= '9'; j->p++)
            if ((v.number = v.number * 10 + (uint64_t)(*j->p - '0')) > MAX_NUMBER)
                return -1;
        if (c == '0' && j->p - start > 1)
            return -1;
    } else {
        int i = 0;
        while (i < 3 && ((size_t)(j->end - j->p) < strlen(word[i]) || memcmp(j->p, word[i], strlen(word[i]))))
            i++;
        if (i == 3)
            return -1;
        j->p += strlen(word[i]);
        v.type = i < 2 ? TRUE_OR_FALSE : NULL_VALUE;
        v.number = i == 1;
    }
    if (key)
        member(j->file, section, key, &v);
    return 0;
}

/* The members of an object or array, at its bracket. No key may be there twice. */
static int json_members(struct json *j, const char *section, int depth)
{
    char keys[MAX_JSON_KEYS][65];
    int count = 0, c, object = *j->p == '{', close = object ? '}' : ']';
    j->p++;
    if (json_peek(j) == close) {
        j->p++;
        return 0;
    }
    do {
        const char *key = NULL;
        if (object) {
            if (count == MAX_JSON_KEYS || json_peek(j) != '"' || json_string(j, keys[count], sizeof keys[0]) != 0)
                return -1;
            key = keys[count++];
            for (int i = 0; i < count - 1; i++)
                if (is(key, keys[i]))
                    return -1;
            if (json_peek(j) != ':')
                return -1;
            j->p++;
        }
        if (json_value(j, section, key, depth) != 0)
            return -1;
        c = json_peek(j);
        if (c != ',' && c != close)
            return -1;
        j->p++;
    } while (c == ',');
    return 0;
}

/* 0, -EBADMSG (damaged) or -ENOTSUP (another format). The rules of the file itself hold for every
 * format, so a newer one is told from a damaged one, and is never overwritten. */
static int parse(struct slot_file *f, ruya_save_kind kind, const unsigned char *text, size_t len)
{
    struct json j = {text, text + len, f};
    const struct version *g[] = {&f->current, &f->previous};
    memset(f, 0, sizeof *f);
    if (json_peek(&j) != '{' || json_members(&j, NULL, 1) != 0 || json_peek(&j) != -1 || !f->has_format)
        return -EBADMSG;
    if (f->format != FORMAT)
        return -ENOTSUP;
    if (f->bad || !f->has_current)
        return -EBADMSG;
    for (int i = 0; i < (f->has_previous ? 2 : 1); i++)
        if (g[i]->seen != ALL_SEEN || (kind == RUYA_STATE ? !g[i]->compat[0] || g[i]->format_id[0] : 0))
            return -EBADMSG;
    return 0;
}

/* --- Writing slot.json ------------------------------------------------------------------------ */

struct text {
    char s[8192]; /* two versions and a game with every text at its longest need less than 5 KiB */
    size_t len;
};

static void add(struct text *t, const char *format, ...)
{
    va_list ap;
    int n;
    va_start(ap, format);
    n = vsnprintf(t->s + t->len, sizeof t->s - t->len, format, ap);
    va_end(ap);
    t->len += (size_t)n;
}

/* `, "key": "text"`, or nothing for "". Our texts have no control characters (text_ok). */
static void add_text(struct text *t, const char *key, const char *s)
{
    if (!*s)
        return;
    add(t, ", \"%s\": \"", key);
    for (; *s; s++)
        add(t, *s == '"' || *s == '\\' ? "\\%c" : "%c", *s);
    add(t, "\"");
}

static void add_version(struct text *t, const char *key, const struct version *g)
{
    add(t, ",\n  \"%s\": { \"n\": %llu, \"saved_at\": %llu, \"size\": %llu, \"sha256\": \"%s\", \"picture\": %s", key,
        (unsigned long long)g->n, (unsigned long long)g->saved_at, (unsigned long long)g->size, g->sha256,
        g->picture ? "true" : "false");
    add(t, ", \"play_seconds\": %llu, \"auto\": %s", (unsigned long long)g->play_seconds, g->autosave ? "true" : "false");
    add_text(t, "title", g->title);
    add_text(t, "progress", g->progress);
    add_text(t, "compat", g->compat);
    add_text(t, "format_id", g->format_id);
    add(t, " }");
}

static void compose(struct text *t, const struct slot_file *f)
{
    t->len = 0;
    add(t, "{\n  \"format\": %d", FORMAT);
    if (f->system[0] || f->game_title[0]) {
        struct text game = {.len = 0};
        add_text(&game, "title", f->game_title);
        add_text(&game, "system", f->system);
        add(t, ",\n  \"game\": { %s }", game.s + 2); /* without the first ", " */
    }
    add_version(t, "current", &f->current);
    if (f->has_previous)
        add_version(t, "previous", &f->previous);
    add(t, "\n}\n");
}

/* --- Folders and files ------------------------------------------------------------------------ */

static void file_name(char out[FILE_NAME], int picture, uint64_t n)
{
    snprintf(out, FILE_NAME, picture ? "picture-%llu.png" : "data-%llu", (unsigned long long)n);
}

/* Whether `name` is a file_name(), and which. */
static int is_file_name(const char *name, int *picture, uint64_t *n)
{
    char same[FILE_NAME];
    *picture = strncmp(name, "picture-", 8) == 0;
    if (!*picture && strncmp(name, "data-", 5) != 0)
        return 0;
    *n = strtoull(name + (*picture ? 8 : 5), NULL, 10);
    file_name(same, *picture, *n);
    return is(name, same);
}

/* Opens the folder of a slot, or of the game when `slot` is NULL, step by step so that no link is
 * followed. `make` makes what is missing and gets each new folder's entry on the disk; it does so
 * for a folder that is there too, since a write that was cut may have made it. */
static int open_folder(const ruya_saves *s, ruya_save_kind kind, const char *slot, int make)
{
    const char *const names[] = {kind == RUYA_STATE ? "states" : "saves", s->game, slot};
    int fd = open(s->base, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    for (int i = 0; fd >= 0 && i < 3 && names[i]; i++) {
        int next = -1, e;
        if (!make || ((mkdirat(fd, names[i], 0700) == 0 || errno == EEXIST) && fsync(fd) == 0))
            next = openat(fd, names[i], OPEN_FOLDER);
        e = errno;
        close(fd);
        errno = e;
        fd = next;
    }
    return fd >= 0 ? fd : errno == ENOENT ? -ENOENT : fault(errno);
}

/* The entries of a folder that stays open. */
static DIR *open_entries(int dir)
{
    int fd = openat(dir, ".", OPEN_FOLDER);
    DIR *d = fd >= 0 ? fdopendir(fd) : NULL;
    if (!d && fd >= 0)
        close(fd);
    return d;
}

/* Opens a regular file, never through a link. -ENOENT, -EBADMSG (it is something else) or a fault. */
static int open_file(int dir, const char *name, uint64_t *size)
{
    struct stat st;
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); /* a FIFO must not block */
    if (fd < 0)
        return errno == ENOENT ? -ENOENT : errno == ELOOP || errno == ENXIO ? -EBADMSG : fault(errno);
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
        *size = (uint64_t)st.st_size;
        return fd;
    }
    close(fd);
    return -EBADMSG;
}

/* Up to `want` bytes; fewer at the end of the file or at an error. */
static size_t read_full(int fd, void *to, size_t want)
{
    size_t got = 0;
    while (got < want) {
        ssize_t n = read(fd, (char *)to + got, want - got);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            break;
        got += (size_t)n;
    }
    return got;
}

/* Makes a file that is not there yet and gets its bytes on the disk. */
static int write_file(int dir, const char *name, const void *data, size_t len)
{
    const char *p = data;
    int e = 0, fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0)
        return fault(errno);
    while (len > 0 && !e) {
        ssize_t n = write(fd, p, len);
        if (n > 0) {
            p += n;
            len -= (size_t)n;
        } else if (n == 0 || errno != EINTR) {
            e = n == 0 ? EIO : errno;
        }
    }
    if (!e && fsync(fd) != 0)
        e = errno;
    if (close(fd) != 0 && !e)
        e = errno;
    return e ? fault(e) : 0;
}

/* Reads and checks slot.json. 0, -ENOENT, -EBADMSG, -ENOTSUP, -ENOMEM or -EIO. */
static int load(int dir, ruya_save_kind kind, struct slot_file *f)
{
    uint64_t size = 0;
    int r, fd = open_file(dir, SLOT_JSON, &size);
    unsigned char *text;
    if (fd < 0)
        return fd;
    if (size > MAX_JSON_BYTES) {
        close(fd);
        return -EBADMSG;
    }
    text = malloc((size_t)size + 1);
    if (!text)
        r = -ENOMEM;
    else if (read_full(fd, text, (size_t)size) != size)
        r = -EIO;
    else
        r = parse(f, kind, text, (size_t)size);
    free(text);
    close(fd);
    return r;
}

/* Checks the bytes of one version against its size and SHA-256, and gives them in a new buffer when
 * `data` is not NULL. 0, -EBADMSG (not whole, or it cannot be read) or -ENOMEM. */
static int load_data(int dir, ruya_save_kind kind, const struct version *g, void **data, size_t *len)
{
    char name[FILE_NAME], hex[65];
    unsigned char part[16384], *all = NULL;
    struct sha256 sum;
    uint64_t size = 0, got = 0;
    int fd;
    file_name(name, 0, g->n);
    if (g->size > (kind == RUYA_STATE ? RUYA_STATE_MAX_BYTES : RUYA_SAVE_MAX_BYTES))
        return -EBADMSG;
    fd = open_file(dir, name, &size);
    if (fd < 0)
        return fd == -ENOMEM ? -ENOMEM : -EBADMSG;
    if (size == g->size && data && !(all = malloc(size ? (size_t)size : 1))) {
        close(fd);
        return -ENOMEM;
    }
    sha256_init(&sum);
    while (size == g->size && got < size) {
        size_t want = all ? (size_t)size : size - got < sizeof part ? (size_t)(size - got) : sizeof part;
        if (read_full(fd, all ? all : part, want) != want)
            break;
        sha256_add(&sum, all ? all : part, want);
        got += want;
    }
    close(fd);
    sha256_hex(&sum, hex);
    if (size != g->size || got != size || !is(hex, g->sha256)) {
        free(all);
        return -EBADMSG;
    }
    if (data) {
        *data = all;
        *len = (size_t)size;
    }
    return 0;
}

/* --- One slot, under its lock ------------------------------------------------------------------ */

/* Takes the slot for writing until `dir` is closed. */
static int lock_slot(int dir)
{
    struct stat st;
    if (flock(dir, LOCK_EX | LOCK_NB) != 0)
        return errno == EWOULDBLOCK ? -EBUSY : fault(errno);
    /* A folder another writer has just deleted (ruya_saves_remove) is no longer the slot's. */
    return fstat(dir, &st) == 0 && st.st_nlink > 0 ? 0 : -EBUSY;
}

/* Deletes our files that `f` does not name (NULL: none is named). No other file is touched. The
 * slot.json on the disk must not be an older one, which names them: the folder is synced first. */
static void sweep(int dir, const struct slot_file *f, int synced)
{
    DIR *d = open_entries(dir);
    struct dirent *entry;
    while (d && (entry = readdir(d)) != NULL) {
        int picture;
        uint64_t n;
        if (is_file_name(entry->d_name, &picture, &n)) {
            if (f && n == f->current.n && (!picture || f->current.picture))
                continue;
            if (f && f->has_previous && n == f->previous.n && (!picture || f->previous.picture))
                continue;
        } else if (!is(entry->d_name, SLOT_JSON_TMP)) {
            continue;
        }
        if (!synced && fsync(dir) != 0)
            break;
        synced = 1;
        unlinkat(dir, entry->d_name, 0);
    }
    if (d)
        closedir(d);
}

/* One above the highest number a file has, whatever slot.json says: a write never meets a file that
 * is there. */
static int next_number(int dir, uint64_t *next)
{
    DIR *d = open_entries(dir);
    struct dirent *entry;
    uint64_t n;
    int picture, e;
    if (!d)
        return fault(errno);
    *next = 1;
    while (errno = 0, (entry = readdir(d)) != NULL)
        if (is_file_name(entry->d_name, &picture, &n) && n >= *next)
            *next = n < MAX_NUMBER ? n + 1 : MAX_NUMBER + 1;
    e = errno;
    closedir(d);
    return e ? fault(e) : *next > MAX_NUMBER ? -EIO : 0;
}

static int fits(const ruya_saves *s, const struct version *g)
{
    if (!g->compat[0])
        return 1; /* a save for every build; a state always has one (parse) */
    for (char **id = s->accepts; *id; id++)
        if (is(g->compat, *id))
            return 1;
    return 0;
}

/* --- The calls --------------------------------------------------------------------------------- */

/* Calls `each` for every slot folder of the game, open. A slot that fails does not stop the others;
 * the first error is the answer. */
static int for_each_slot(const ruya_saves *s, ruya_save_kind kind,
                         int (*each)(const ruya_saves *, ruya_save_kind, const char *slot, int dir, void *arg),
                         void *arg)
{
    int r = 0, folder = open_folder(s, kind, NULL, 0);
    struct dirent *entry;
    DIR *d;
    if (folder < 0)
        return folder == -ENOENT ? 0 : folder; /* nothing was saved yet */
    d = open_entries(folder);
    if (!d)
        r = fault(errno);
    while (d && (errno = 0, entry = readdir(d)) != NULL) {
        int dir, e = 0;
        if (!name_ok(entry->d_name, 32))
            continue;
        dir = openat(folder, entry->d_name, OPEN_FOLDER);
        if (dir >= 0) {
            e = each(s, kind, entry->d_name, dir, arg);
            close(dir);
        } else if (errno != ENOTDIR && errno != ELOOP && errno != ENOENT) { /* a file, a link, or gone: no slot */
            e = fault(errno);
        }
        if (!r)
            r = e;
    }
    if (d && !r && errno)
        r = fault(errno);
    if (d)
        closedir(d);
    close(folder);
    return r;
}

static int sweep_slot(const ruya_saves *s, ruya_save_kind kind, const char *slot, int dir, void *arg)
{
    struct slot_file f;
    int r;
    (void)s, (void)slot, (void)arg;
    if (lock_slot(dir) != 0)
        return 0; /* it is being written */
    r = load(dir, kind, &f);
    if (r == 0 || r == -ENOENT) /* of a damaged or a newer slot.json nobody knows what it names */
        sweep(dir, r == 0 ? &f : NULL, 0);
    return 0;
}

static int open_game(const char *game, const char *system, const char *title, const ruya_saves_options *options,
                     ruya_saves **out)
{
    const char *base = getenv("XDG_DATA_HOME"), *home = getenv("HOME");
    size_t count = 0;
    ruya_saves *s;
    int n, fd;
    *out = NULL;
    if (!name_ok(game, 64))
        return -EINVAL;
    for (; options && options->accepts && options->accepts[count]; count++)
        if (!id_ok(options->accepts[count]))
            return -EINVAL;
    s = calloc(1, sizeof *s);
    if (!s || !(s->accepts = calloc(count + 1, sizeof *s->accepts))) {
        free(s);
        return -ENOMEM;
    }
    for (size_t i = 0; i < count; i++)
        if (!(s->accepts[i] = strdup(options->accepts[i]))) {
            ruya_saves_close(s);
            return -ENOMEM;
        }
    strcpy(s->game, game);
    strcpy(s->system, system);
    /* A game's name may be a file's name: one the rules refuse is left out, never an error. */
    if (title && text_ok(title, TITLE_CHARS))
        strcpy(s->game_title, title);

    /* As the XDG base directory specification says: a relative path counts as unset. */
    if (base && base[0] == '/')
        n = snprintf(s->base, sizeof s->base, "%s", base);
    else
        n = snprintf(s->base, sizeof s->base, "%s/.local/share", home ? home : "");
    errno = ENAMETOOLONG;
    fd = n < (int)sizeof s->base ? open(s->base, O_RDONLY | O_DIRECTORY | O_CLOEXEC) : -1;
    if (fd < 0) {
        /* Only this says that there is no folder; after any other error it may be there, with saves in it. */
        int r = errno == ENOENT || errno == ENOTDIR ? -ENOENT : fault(errno);
        ruya_saves_close(s);
        return r;
    }
    close(fd);
    for_each_slot(s, RUYA_SAVE, sweep_slot, NULL);
    for_each_slot(s, RUYA_STATE, sweep_slot, NULL);
    *out = s;
    return 0;
}

int ruya_saves_open(const char *game, const ruya_saves_options *options, ruya_saves **out)
{
    return open_game(game ? game : "main", "", options ? options->game_title : NULL, options, out);
}

int ruya_saves_open_rom(const char *sha1, const char *system, const char *title,
                        const ruya_saves_options *options, ruya_saves **out)
{
    char game[45];
    *out = NULL;
    if (!sha1 || strlen(sha1) != 40 || !only(sha1, 40, DIGITS "abcdef") || !system ||
        !only(system, 32, LOWER DIGITS "_"))
        return -EINVAL;
    snprintf(game, sizeof game, "rom-%s", sha1);
    return open_game(game, system, title, options, out);
}

void ruya_saves_close(ruya_saves *s)
{
    if (!s)
        return;
    for (char **id = s->accepts; *id; id++)
        free(*id);
    free(s->accepts);
    free(s);
}

static int has_slot_json(int dir)
{
    struct stat st;
    return fstatat(dir, SLOT_JSON, &st, AT_SYMLINK_NOFOLLOW) == 0;
}

static int count_slot(const ruya_saves *s, ruya_save_kind kind, const char *slot, int dir, void *arg)
{
    (void)s, (void)kind, (void)slot;
    *(int *)arg += has_slot_json(dir);
    return 0;
}

/* The slot's folder; the first write of a slot makes it. */
static int open_for_write(const ruya_saves *s, ruya_save_kind kind, const char *slot)
{
    int slots = 0, dir = open_folder(s, kind, slot, 0);
    if (dir >= 0) {
        if (has_slot_json(dir))
            return dir;
        close(dir);
    } else if (dir != -ENOENT) {
        return dir;
    }
    for_each_slot(s, kind, count_slot, &slots); /* one we cannot look at is no reason to refuse a save */
    if (slots >= RUYA_SAVES_MAX_SLOTS)
        return -EFBIG;
    dir = open_folder(s, kind, slot, 1);
    return dir == -ENOENT ? -EIO : dir; /* the data folder itself went away */
}

/* A PNG within the limits: its signature, then the IHDR chunk with the width and the height. */
static int picture_ok(const unsigned char *p, size_t len)
{
    unsigned long size[2];
    if (len < 33 || len > RUYA_PICTURE_MAX_BYTES || memcmp(p, "\x89PNG\r\n\x1a\n\0\0\0\rIHDR", 16) != 0)
        return 0;
    for (int i = 0; i < 2; i++)
        size[i] = (unsigned long)p[16 + 4 * i] << 24 | (unsigned long)p[17 + 4 * i] << 16 |
                  (unsigned long)p[18 + 4 * i] << 8 | p[19 + 4 * i];
    return size[0] >= 1 && size[0] <= RUYA_PICTURE_MAX_WIDTH && size[1] >= 1 && size[1] <= RUYA_PICTURE_MAX_HEIGHT;
}

/* Copies what the caller says into `g`. -EINVAL when a rule refuses it. NULL and "" are the same. */
static int describe(struct version *g, const ruya_save_info *i)
{
    const char *title = i->title ? i->title : "", *progress = i->progress ? i->progress : "";
    const char *compat = i->compat ? i->compat : "", *format_id = i->format_id ? i->format_id : "";
    time_t now = time(NULL);
    if ((*title && !text_ok(title, TITLE_CHARS)) || (*progress && !text_ok(progress, PROGRESS_CHARS)) ||
        (*compat ? !id_ok(compat) : i->kind == RUYA_STATE) ||
        (*format_id && (!id_ok(format_id) || i->kind == RUYA_STATE)) || i->play_seconds > MAX_NUMBER)
        return -EINVAL;
    memset(g, 0, sizeof *g);
    strcpy(g->title, title);
    strcpy(g->progress, progress);
    strcpy(g->compat, compat);
    strcpy(g->format_id, format_id);
    g->play_seconds = i->play_seconds;
    g->autosave = i->autosave != 0;
    g->saved_at = now > 0 ? (uint64_t)now : 0;
    return 0;
}

/* The write itself, under the lock. The order of its steps is the promise of the whole file. */
static int commit(const ruya_saves *s, int dir, const ruya_save_info *info, struct version *g, const void *data,
                  size_t len)
{
    char data_name[FILE_NAME], picture_name[FILE_NAME];
    struct slot_file f;
    struct sha256 sum;
    struct text json;
    int keep, r = load(dir, info->kind, &f);
    if (r == -ENOTSUP || r == -EIO || r == -ENOMEM)
        return r; /* a slot of a newer format, or one we cannot see, is not ours to replace */
    if (r != 0)
        memset(&f, 0, sizeof f);
    r = next_number(dir, &g->n);
    if (r != 0)
        return r;

    /* The old save becomes the previous one only when it is whole; else the one before it stays. */
    keep = info->kind == RUYA_SAVE || f.current.size <= MAX_PREVIOUS_STATE;
    if (f.has_current && (keep || f.has_previous)) { /* else its bytes decide nothing: do not read them */
        r = load_data(dir, info->kind, &f.current, NULL, NULL);
        if (r == -ENOMEM)
            return r;
        if (r == 0) {
            f.has_previous = keep;
            f.previous = f.current;
        }
    }
    if (f.previous.n >= g->n)
        f.has_previous = 0; /* its file is gone, and the number is about to be another file's */

    g->size = len;
    sha256_init(&sum);
    sha256_add(&sum, data, len);
    sha256_hex(&sum, g->sha256);
    f.current = *g;
    strcpy(f.system, s->system);
    strcpy(f.game_title, s->game_title);
    compose(&json, &f);

    /* 1. The new files, each synced. 2. The folder, so that their names are on the disk too.
     * 3. The rename: before it a reader finds the old save, after it the new one. */
    file_name(data_name, 0, g->n);
    file_name(picture_name, 1, g->n);
    unlinkat(dir, SLOT_JSON_TMP, 0);
    r = write_file(dir, data_name, data, len);
    if (r == 0 && g->picture)
        r = write_file(dir, picture_name, info->picture, info->picture_len);
    if (r == 0)
        r = write_file(dir, SLOT_JSON_TMP, json.s, json.len);
    if (r == 0 && (fsync(dir) != 0 || renameat(dir, SLOT_JSON_TMP, dir, SLOT_JSON) != 0))
        r = fault(errno);
    if (r != 0) {
        unlinkat(dir, data_name, 0);
        unlinkat(dir, picture_name, 0);
        unlinkat(dir, SLOT_JSON_TMP, 0);
        return r;
    }
    /* 4. The rename itself on the disk; only then may the files go that the old slot.json names. */
    if (fsync(dir) != 0)
        return -EIO; /* also when the disk is full: the new save may be the one that is there */
    sweep(dir, &f, 1);
    return 0;
}

int ruya_saves_write(ruya_saves *s, const ruya_save_info *info, const void *data, size_t len)
{
    struct version g;
    int dir, r;
    if (!s || !info || !kind_ok(info->kind) || !name_ok(info->slot, 32) || (!data && len > 0) ||
        describe(&g, info) != 0)
        return -EINVAL;
    if (len > (info->kind == RUYA_STATE ? RUYA_STATE_MAX_BYTES : RUYA_SAVE_MAX_BYTES))
        return -EFBIG;
    g.picture = info->picture && picture_ok(info->picture, info->picture_len);
    dir = open_for_write(s, info->kind, info->slot);
    if (dir < 0)
        return dir;
    r = lock_slot(dir);
    if (r == 0)
        r = commit(s, dir, info, &g, data, len);
    close(dir); /* and the lock with it */
    return r != 0 ? r : info->picture && !g.picture;
}

int ruya_saves_read(ruya_saves *s, ruya_save_kind kind, const char *slot, void **data, size_t *len)
{
    struct slot_file f;
    int dir, r;
    *data = NULL;
    *len = 0;
    if (!s || !kind_ok(kind) || !name_ok(slot, 32))
        return -EINVAL;
    dir = open_folder(s, kind, slot, 0);
    if (dir < 0)
        return dir;
    r = load(dir, kind, &f);
    for (int tries = 0; r == 0; tries++) {
        struct version tried = f.current;
        r = fits(s, &f.current) ? load_data(dir, kind, &f.current, data, len) : -ENOTSUP;
        if (r != -EBADMSG)
            break;
        /* Damaged, or a writer replaced it since we read slot.json (a reader takes no lock, so it
         * never makes a write fail): look again, and use the previous one when nothing changed. */
        r = load(dir, kind, &f);
        if (r == 0 && ((f.current.n == tried.n && is(f.current.sha256, tried.sha256)) || tries == 4)) {
            r = !f.has_previous ? -EBADMSG : !fits(s, &f.previous) ? -ENOTSUP
                                           : load_data(dir, kind, &f.previous, data, len);
            r = r == 0 ? 1 : r;
            break;
        }
    }
    close(dir);
    return r;
}

/* What an item's texts point into; `slot` comes first, so info.slot is the block to free. */
struct item_texts {
    char slot[33];
    struct version version;
    char picture_path[];
};

struct items {
    ruya_save_item *list;
    size_t count;
};

static const char *or_null(const char *s)
{
    return *s ? s : NULL;
}

static int list_slot(const ruya_saves *s, ruya_save_kind kind, const char *slot, int dir, void *arg)
{
    struct items *items = arg;
    size_t path = strlen(s->base) + strlen(s->game) + strlen(slot) + FILE_NAME + 16;
    struct item_texts *t;
    struct slot_file f;
    ruya_save_item *item;
    char name[FILE_NAME];
    struct stat st;
    int r = load(dir, kind, &f);
    if (r == -ENOENT)
        return 0; /* no save yet */
    if (r == -ENOMEM)
        return r;
    item = realloc(items->list, (items->count + 1) * sizeof *item);
    if (!item)
        return -ENOMEM;
    items->list = item;
    t = calloc(1, sizeof *t + path);
    if (!t)
        return -ENOMEM;
    item += items->count++;
    memset(item, 0, sizeof *item);
    strcpy(t->slot, slot);
    item->info.kind = kind;
    item->info.slot = t->slot;
    item->damaged = r != 0 && r != -ENOTSUP;
    if (r != 0)
        return 0; /* nothing more is known; of a newer format neither */
    t->version = f.current;
    item->info.title = or_null(t->version.title);
    item->info.progress = or_null(t->version.progress);
    item->info.compat = or_null(t->version.compat);
    item->info.format_id = or_null(t->version.format_id);
    item->info.play_seconds = f.current.play_seconds;
    item->info.autosave = f.current.autosave;
    item->saved_at = f.current.saved_at;
    item->size = f.current.size;
    item->fits = fits(s, &f.current);
    file_name(name, 1, f.current.n);
    if (f.current.picture && fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && S_ISREG(st.st_mode) &&
        (uint64_t)st.st_size <= RUYA_PICTURE_MAX_BYTES) {
        snprintf(t->picture_path, path, "%s/%s/%s/%s/%s", s->base, kind == RUYA_STATE ? "states" : "saves", s->game,
                 slot, name);
        item->picture_path = t->picture_path;
    }
    return 0;
}

static int newest_first(const void *a, const void *b)
{
    const ruya_save_item *x = a, *y = b;
    if (x->saved_at != y->saved_at)
        return x->saved_at < y->saved_at ? 1 : -1;
    return strcmp(x->info.slot, y->info.slot);
}

int ruya_saves_list(ruya_saves *s, ruya_save_kind kind, ruya_save_item **list, size_t *count)
{
    struct items items = {NULL, 0};
    int r;
    *list = NULL;
    *count = 0;
    if (!s || !kind_ok(kind))
        return -EINVAL;
    r = for_each_slot(s, kind, list_slot, &items);
    if (r != 0 || items.count == 0) {
        ruya_saves_list_free(items.list, items.count);
        return r;
    }
    qsort(items.list, items.count, sizeof *items.list, newest_first);
    *list = items.list;
    *count = items.count;
    return 0;
}

void ruya_saves_list_free(ruya_save_item *list, size_t count)
{
    for (size_t i = 0; i < count; i++)
        free((void *)list[i].info.slot); /* struct item_texts */
    free(list);
}

int ruya_saves_remove(ruya_saves *s, ruya_save_kind kind, const char *slot)
{
    int dir, folder, r;
    if (!s || !kind_ok(kind) || !name_ok(slot, 32))
        return -EINVAL;
    dir = open_folder(s, kind, slot, 0);
    if (dir < 0)
        return dir;
    r = lock_slot(dir);
    /* slot.json goes first and for good: without it no other file means anything. */
    if (r == 0 && (unlinkat(dir, SLOT_JSON, 0) != 0 || fsync(dir) != 0))
        r = errno == ENOENT ? -ENOENT : -EIO;
    if (r == 0) {
        sweep(dir, NULL, 1);
        folder = open_folder(s, kind, NULL, 0);
        if (folder >= 0) {
            unlinkat(folder, slot, AT_REMOVEDIR); /* not when it holds a file of yours */
            close(folder);
        }
    }
    close(dir);
    return r;
}
