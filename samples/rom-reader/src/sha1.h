/* SPDX-License-Identifier: CC0-1.0 */
/* A small SHA-1 (FIPS 180-4), enough to print the hash the console's ROM records carry. */
#ifndef ROM_READER_SHA1_H
#define ROM_READER_SHA1_H

#include <stddef.h>
#include <stdint.h>

struct sha1 {
    uint32_t h[5];
    uint64_t length; /* bytes so far */
    unsigned char block[64];
    size_t used; /* bytes in block */
};

void sha1_init(struct sha1 *s);
void sha1_update(struct sha1 *s, const void *data, size_t size);
/* The digest as 40 lowercase hex digits and a NUL. */
void sha1_hex(struct sha1 *s, char hex[41]);

/* The SHA-1 of everything the fd reads from offset `from` (pread: the fd's own offset is not moved),
 * as hex, and the offset where the file ended, its size. 0, or the errno of the read that failed. */
int sha1_fd(int fd, uint64_t from, char hex[41], uint64_t *size);

#endif
