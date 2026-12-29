/* SPDX-License-Identifier: CC0-1.0 */
/*
 * What tests/run-cases.py asks the library to do with the slot `slot` of $XDG_DATA_HOME:
 *
 *     case-tool read save|state [<compat>...]     open it (with those ids as `accepts`), read and list
 *     case-tool write save|state <title> <compat> <format_id>    write standard input ("" leaves a text out)
 *
 * It prints one "<key> <value>" per line; a text and the data are in hexadecimal.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../ruya-saves.h"

static void print_hex(const char *key, const void *data, size_t len)
{
    const unsigned char *p = data;
    printf("%s ", key);
    for (size_t i = 0; i < len; i++)
        printf("%02x", p[i]);
    printf("\n");
}

static void print_text(const char *key, const char *text)
{
    if (text)
        print_hex(key, text, strlen(text));
}

static int read_slot(ruya_save_kind kind, const char *const *accepts)
{
    const ruya_saves_options options = {.accepts = accepts};
    ruya_save_item *list;
    ruya_saves *s;
    size_t len, count;
    void *data;
    int r = ruya_saves_open(NULL, &options, &s);
    if (r != 0) {
        fprintf(stderr, "case-tool: cannot open the saves: %s\n", strerror(-r));
        return 1;
    }
    r = ruya_saves_read(s, kind, "slot", &data, &len);
    printf("read %s\n", r == 0 ? "current" : r == 1 ? "previous" : r == -ENOENT ? "missing" : r == -EBADMSG ? "damaged"
                      : r == -ENOTSUP ? "unsupported" : r == -EIO ? "refused" : strerror(-r));
    if (r >= 0)
        print_hex("data", data, len);
    free(data);
    r = ruya_saves_list(s, kind, &list, &count);
    printf("items %s\n", r != 0 ? strerror(-r) : count == 0 ? "0" : count == 1 ? "1" : "many");
    if (count == 1) {
        const ruya_save_info *i = &list[0].info;
        printf("damaged %d\nfits %d\nsaved_at %llu\nsize %llu\nplay_seconds %llu\nauto %d\n", list[0].damaged,
               list[0].fits, (unsigned long long)list[0].saved_at, (unsigned long long)list[0].size,
               (unsigned long long)i->play_seconds, i->autosave);
        print_text("title", i->title);
        print_text("progress", i->progress);
        print_text("compat", i->compat);
        print_text("format_id", i->format_id);
        print_text("picture", list[0].picture_path);
    }
    ruya_saves_list_free(list, count);
    ruya_saves_close(s);
    return 0;
}

static int write_slot(ruya_save_kind kind, char **text)
{
    const ruya_save_info i = {.kind = kind, .slot = "slot", .title = text[0], .progress = text[0],
                              .play_seconds = 4210, .compat = text[1], .format_id = text[2]};
    static char data[1 << 20];
    size_t len = fread(data, 1, sizeof data, stdin);
    ruya_saves *s;
    int r = ruya_saves_open_rom("8934c031e251c4b3089ded14842e59a816a1a843", "chip8", text[0], NULL, &s);
    if (r == 0) {
        r = ruya_saves_write(s, &i, data, len);
        ruya_saves_close(s);
    }
    printf("write %s\n", r == 0 ? "ok" : strerror(-r));
    return 0;
}

int main(int argc, char **argv)
{
    ruya_save_kind kind = argc > 2 && strcmp(argv[2], "state") == 0 ? RUYA_STATE : RUYA_SAVE;
    if (argc > 2 && strcmp(argv[1], "read") == 0)
        return read_slot(kind, (const char *const *)argv + 3); /* argv ends with a NULL */
    if (argc == 6 && strcmp(argv[1], "write") == 0)
        return write_slot(kind, argv + 3);
    fprintf(stderr, "usage: case-tool read save|state [<compat>...] | write save|state <title> <compat> <format_id>\n");
    return 2;
}
