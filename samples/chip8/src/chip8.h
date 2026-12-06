/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The CHIP-8 machine: a pure module (no SDL, no bus, no file, no clock), so a test runs it on any
 * host with a C compiler. The window, the controller, the ROM door and the save file are
 * src/main.c, src/door.c and src/save.c.
 *
 * The quirk choices (the ones ROMs disagree on) are written in the README.
 */
#ifndef CHIP8_CORE_H
#define CHIP8_CORE_H

#include <stddef.h>
#include <stdint.h>

#define CHIP8_W 64
#define CHIP8_H 32
#define CHIP8_MEM 4096
#define CHIP8_PROGRAM 0x200
/* The largest program: what is left of the 4096 bytes after the first 0x200. */
#define CHIP8_MAX_ROM (CHIP8_MEM - CHIP8_PROGRAM)
/* One 60 Hz frame runs this many instructions (600 per second). */
#define CHIP8_CYCLES_PER_FRAME 10

/* What a cycle can answer: 0 is fine, the rest stops the machine. */
enum {
    CHIP8_OK = 0,
    CHIP8_BAD_OPCODE = -1, /* an instruction the machine does not know */
    CHIP8_STACK = -2       /* a return with nothing to return to, or 17 calls deep */
};

typedef struct {
    uint8_t mem[CHIP8_MEM];
    uint8_t v[16];
    uint16_t i;
    uint16_t pc;
    uint8_t sp;
    uint16_t stack[16];
    uint8_t dt; /* delay timer, counts down at 60 Hz */
    uint8_t st; /* sound timer, counts down at 60 Hz; the beep sounds while it is above 0 */
    uint32_t rng;
    uint8_t fb[CHIP8_W * CHIP8_H]; /* one byte per pixel, 0 or 1, row by row */
    uint16_t keys;                 /* bit k: key k is down; not part of a save */
    uint32_t rom_crc;              /* CRC-32 of the loaded program */
    uint16_t rom_len;
} Chip8;

/* A cleared machine with the font at 0x000 and the program counter at 0x200. `seed` starts the
 * random numbers (0 is taken as 1), so a run is the same every time. */
void chip8_reset(Chip8 *m, uint32_t seed);

/* Copies a program to 0x200. 0, or -1 when it is empty or longer than CHIP8_MAX_ROM. */
int chip8_load(Chip8 *m, const uint8_t *rom, size_t len);

/* One instruction. CHIP8_OK or the reason the machine stopped (it does not advance past it). */
int chip8_cycle(Chip8 *m);

/* The two timers count down by one (call it at 60 Hz). */
void chip8_timers(Chip8 *m);

/* One 60 Hz frame: CHIP8_CYCLES_PER_FRAME instructions, then the timers. The first error stops it. */
int chip8_frame(Chip8 *m);

/* Key `k` (0 to 15) goes down or up. */
void chip8_key(Chip8 *m, unsigned k, int down);

/* 1 while the sound timer runs. */
int chip8_beeping(const Chip8 *m);

/* FNV-1a of the display, 32 bits: what a test compares, whatever the window does. */
uint32_t chip8_display_hash(const Chip8 *m);

/* The plain sentence for an error code. */
const char *chip8_error_text(int err);

/* CRC-32 (IEEE) of `len` bytes. */
uint32_t chip8_crc32(const void *data, size_t len);

/* The whole machine as a save: memory, registers, stack, timers, random state and display (the
 * keys are not part of it), then a CRC-32 over all of it. CHIP8_SAVE_SIZE bytes, little-endian. */
#define CHIP8_SAVE_SIZE 6218
size_t chip8_serialise(const Chip8 *m, uint8_t *out, size_t cap);

/* Reads such a save. 0, or -1 when its size, magic, checksum or any register is not what a machine
 * ever writes; `m` is unchanged then. */
int chip8_restore(Chip8 *m, const uint8_t *in, size_t len);

#endif
