/* SPDX-License-Identifier: CC0-1.0 */
/*
 * hex2bin IN.hex OUT.bin: the bytes of a commented hex text file. A `;` starts a comment that runs
 * to the end of the line; everything else is bytes of exactly two hex digits, separated by white
 * space. That is how the test ROM lives in the repository as text (rom/test.ch8.hex), and the
 * Makefile turns it into the ignored binary tests/test.ch8.
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    FILE *in, *out;
    int c, hi = -1, line = 1, comment = 0, bytes = 0;

    if (argc != 3) {
        fprintf(stderr, "usage: hex2bin IN.hex OUT.bin\n");
        return 2;
    }
    in = fopen(argv[1], "r");
    out = in ? fopen(argv[2], "wb") : NULL;
    if (!in || !out) {
        perror(in ? argv[2] : argv[1]);
        return 1;
    }
    while ((c = fgetc(in)) != EOF) {
        if (c == '\n') {
            line++;
            comment = 0;
        }
        if (comment || c == ';') {
            if (!comment && hi >= 0) {
                fprintf(stderr, "%s:%d: a byte is two hex digits\n", argv[1], line);
                return 1;
            }
            comment = 1;
            continue;
        }
        if (isspace(c)) {
            if (hi >= 0) {
                fprintf(stderr, "%s:%d: a byte is two hex digits\n", argv[1], line);
                return 1;
            }
            continue;
        }
        if (!isxdigit(c)) {
            fprintf(stderr, "%s:%d: '%c' is not a hex digit\n", argv[1], line, c);
            return 1;
        }
        c = isdigit(c) ? c - '0' : (tolower(c) - 'a' + 10);
        if (hi < 0) {
            hi = c;
        } else {
            fputc(hi << 4 | c, out);
            bytes++;
            hi = -1;
        }
    }
    if (hi >= 0) {
        fprintf(stderr, "%s:%d: a byte is two hex digits\n", argv[1], line);
        return 1;
    }
    if (fclose(out) != 0 || bytes == 0) {
        fprintf(stderr, "%s: %s\n", argv[2], bytes ? "write failed" : "no bytes");
        return 1;
    }
    return 0;
}
