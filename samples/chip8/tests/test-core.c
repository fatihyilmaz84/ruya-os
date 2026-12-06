/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The CHIP-8 core's test: every instruction of the standard set and the choices the README names
 * (the quirks), the timers, the save, and the test ROM (rom/test.ch8.hex, built to tests/test.ch8)
 * run headless: its self-test digits and the display hash after N frames, then the box it moves
 * with the keys. No SDL, no bus: `test-core tests/test.ch8`.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../src/chip8.h"

static int failures;

#define CHECK(cond)                                                                    \
    do {                                                                               \
        if (!(cond)) {                                                                 \
            fprintf(stderr, "test-core: %s:%d: FAILED: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                \
        }                                                                              \
    } while (0)

/* A machine that holds the words (two bytes each, big-endian, as CHIP-8 writes them) at 0x200. */
static void prog(Chip8 *m, const uint16_t *words, size_t n)
{
    uint8_t rom[64];
    for (size_t i = 0; i < n; i++) {
        rom[2 * i] = (uint8_t)(words[i] >> 8);
        rom[2 * i + 1] = (uint8_t)words[i];
    }
    chip8_reset(m, 1);
    CHECK(chip8_load(m, rom, 2 * n) == 0);
}

/* Runs `n` instructions of a program; returns the last answer. */
static int run(Chip8 *m, int n)
{
    int err = CHIP8_OK;
    while (n-- > 0 && err == CHIP8_OK)
        err = chip8_cycle(m);
    return err;
}

#define P(...) ((const uint16_t[]){__VA_ARGS__})
#define N(...) (sizeof(P(__VA_ARGS__)) / sizeof(uint16_t))
/* A fresh machine with these words, run for as many instructions as there are words. */
#define RUN(m, ...)                          \
    do {                                     \
        prog(&(m), P(__VA_ARGS__), N(__VA_ARGS__)); \
        CHECK(run(&(m), (int)N(__VA_ARGS__)) == CHIP8_OK); \
    } while (0)

static int lit(const Chip8 *m, int x, int y)
{
    return m->fb[y * CHIP8_W + x];
}

static void test_reset_and_load(void)
{
    Chip8 m;
    uint8_t big[CHIP8_MAX_ROM + 1] = {0};
    chip8_reset(&m, 0);
    CHECK(m.pc == 0x200 && m.sp == 0 && m.rng == 1);
    CHECK(m.mem[0] == 0xF0 && m.mem[4] == 0xF0 && m.mem[5] == 0x20 && m.mem[79] == 0x80); /* 0, 1, F */
    CHECK(chip8_load(&m, big, 0) == -1);
    CHECK(chip8_load(&m, big, sizeof big) == -1);
    CHECK(chip8_load(&m, big, CHIP8_MAX_ROM) == 0 && m.rom_len == CHIP8_MAX_ROM);
    CHECK(CHIP8_MAX_ROM == 3584);
}

static void test_flow(void)
{
    Chip8 m;
    /* 1NNN jumps, 2NNN calls and 00EE returns. */
    RUN(m, 0x1206);
    CHECK(m.pc == 0x206);
    RUN(m, 0x2206);
    CHECK(m.pc == 0x206 && m.sp == 1 && m.stack[0] == 0x202);
    prog(&m, P(0x2204, 0x0000, 0x00EE), 3);
    CHECK(run(&m, 2) == CHIP8_OK && m.pc == 0x202 && m.sp == 0);
    /* 00EE with nothing to return to, and 17 calls deep: the machine stops at that instruction. */
    prog(&m, P(0x00EE), 1);
    CHECK(run(&m, 1) == CHIP8_STACK && m.pc == 0x200);
    prog(&m, P(0x2200), 1);
    CHECK(run(&m, 17) == CHIP8_STACK && m.sp == 16 && m.pc == 0x200);
    /* 0NNN other than 00E0 and 00EE is a call to a machine routine: ignored. */
    RUN(m, 0x0123);
    CHECK(m.pc == 0x202);
    /* BNNN adds V0, not VX. */
    RUN(m, 0x6004, 0x6105, 0xB300);
    CHECK(m.pc == 0x304);
    /* The four skips, taken and not taken. */
    RUN(m, 0x6107, 0x3107);
    CHECK(m.pc == 0x206);
    RUN(m, 0x6107, 0x3108);
    CHECK(m.pc == 0x204);
    RUN(m, 0x6107, 0x4108);
    CHECK(m.pc == 0x206);
    RUN(m, 0x6107, 0x4107);
    CHECK(m.pc == 0x204);
    RUN(m, 0x6107, 0x6207, 0x5120);
    CHECK(m.pc == 0x208);
    RUN(m, 0x6107, 0x6208, 0x5120);
    CHECK(m.pc == 0x206);
    RUN(m, 0x6107, 0x6208, 0x9120);
    CHECK(m.pc == 0x208);
    RUN(m, 0x6107, 0x6207, 0x9120);
    CHECK(m.pc == 0x206);
}

static void test_registers_and_alu(void)
{
    Chip8 m;
    RUN(m, 0x61AB);
    CHECK(m.v[1] == 0xAB);
    RUN(m, 0x61FF, 0x7102); /* 7XNN wraps and leaves VF alone */
    CHECK(m.v[1] == 0x01 && m.v[0xF] == 0);
    RUN(m, 0x6F01, 0x61FF, 0x7102);
    CHECK(m.v[0xF] == 1);
    RUN(m, 0x6105, 0x8210);
    CHECK(m.v[2] == 5);
    /* OR, AND, XOR leave VF alone (the quirk the README names). */
    RUN(m, 0x6F01, 0x610C, 0x6203, 0x8121);
    CHECK(m.v[1] == 0x0F && m.v[0xF] == 1);
    RUN(m, 0x610C, 0x620A, 0x8122);
    CHECK(m.v[1] == 0x08);
    RUN(m, 0x610C, 0x620A, 0x8123);
    CHECK(m.v[1] == 0x06);
    /* 8XY4: carry. */
    RUN(m, 0x61F0, 0x6220, 0x8124);
    CHECK(m.v[1] == 0x10 && m.v[0xF] == 1);
    RUN(m, 0x61F0, 0x6208, 0x8124);
    CHECK(m.v[1] == 0xF8 && m.v[0xF] == 0);
    /* 8XY5: VF is 1 when there is no borrow, also for equal values. */
    RUN(m, 0x6105, 0x6203, 0x8125);
    CHECK(m.v[1] == 2 && m.v[0xF] == 1);
    RUN(m, 0x6103, 0x6205, 0x8125);
    CHECK(m.v[1] == 0xFE && m.v[0xF] == 0);
    RUN(m, 0x6104, 0x6204, 0x8125);
    CHECK(m.v[1] == 0 && m.v[0xF] == 1);
    /* 8XY7: VX = VY - VX. */
    RUN(m, 0x6103, 0x6209, 0x8127);
    CHECK(m.v[1] == 6 && m.v[0xF] == 1);
    RUN(m, 0x6109, 0x6203, 0x8127);
    CHECK(m.v[1] == 0xFA && m.v[0xF] == 0);
    RUN(m, 0x6105, 0x6205, 0x8127); /* equal values: no borrow, VF is 1 */
    CHECK(m.v[1] == 0 && m.v[0xF] == 1);
    /* 8XY6 and 8XYE shift VX in place; VY is not read (the quirk the README names). */
    RUN(m, 0x6107, 0x6220, 0x8126);
    CHECK(m.v[1] == 3 && m.v[0xF] == 1 && m.v[2] == 0x20);
    RUN(m, 0x6106, 0x8126);
    CHECK(m.v[1] == 3 && m.v[0xF] == 0);
    RUN(m, 0x6181, 0x812E);
    CHECK(m.v[1] == 0x02 && m.v[0xF] == 1);
    RUN(m, 0x6140, 0x812E);
    CHECK(m.v[1] == 0x80 && m.v[0xF] == 0);
    /* The flag is written last: with VF as the target it is the flag that stays. */
    RUN(m, 0x6FF0, 0x6220, 0x8F24);
    CHECK(m.v[0xF] == 1);
    RUN(m, 0x6F03, 0x6201, 0x8F25);
    CHECK(m.v[0xF] == 1);
}

static void test_index_random_and_memory(void)
{
    Chip8 a, b;
    uint8_t first, second;
    RUN(a, 0xA123);
    CHECK(a.i == 0x123);
    /* CXNN is the generator's byte masked, and the same seed gives the same bytes. */
    RUN(a, 0xC10F, 0xC20F);
    prog(&b, P(0xC1FF, 0xC2FF), 2);
    run(&b, 2);
    first = b.v[1];
    second = b.v[2];
    CHECK(a.v[1] == (first & 0x0F) && a.v[2] == (second & 0x0F));
    CHECK(first != second);
    RUN(a, 0xC100);
    CHECK(a.v[1] == 0);
    /* FX1E adds VX and leaves VF alone (the quirk). */
    RUN(a, 0xA0FF, 0x6F00, 0x6102, 0xF11E);
    CHECK(a.i == 0x101 && a.v[0xF] == 0);
    /* I wraps round the 4096 bytes, so the machine always holds an I that a save restores (an I
     * of 0x1001 was written and then refused by chip8_restore). */
    {
        uint8_t buf[CHIP8_SAVE_SIZE];
        Chip8 back;
        RUN(a, 0xAFFF, 0x6002, 0xF01E);
        CHECK(a.i == 0x001);
        CHECK(chip8_serialise(&a, buf, sizeof buf) == CHIP8_SAVE_SIZE && chip8_restore(&back, buf, sizeof buf) == 0 &&
              back.i == 0x001);
    }
    /* FX29: the glyph of the low nibble of VX. */
    RUN(a, 0x612A, 0xF129);
    CHECK(a.i == 0x0A * 5);
    /* FX33: hundreds, tens, ones. */
    RUN(a, 0xA300, 0x6109, 0xF133);
    CHECK(a.mem[0x300] == 0 && a.mem[0x301] == 0 && a.mem[0x302] == 9);
    RUN(a, 0xA300, 0x61FF, 0xF133);
    CHECK(a.mem[0x300] == 2 && a.mem[0x301] == 5 && a.mem[0x302] == 5);
    /* FX55 and FX65 move V0 to VX and leave I where it was (the quirk). */
    RUN(a, 0xA310, 0x6001, 0x6102, 0x6203, 0xF155);
    CHECK(a.mem[0x310] == 1 && a.mem[0x311] == 2 && a.mem[0x312] == 0 && a.i == 0x310);
    RUN(a, 0xA310, 0x6001, 0x6102, 0xF155, 0x6000, 0x6100, 0xF165);
    CHECK(a.v[0] == 1 && a.v[1] == 2 && a.i == 0x310);
    /* Memory is 4096 bytes round: an access past the end wraps, it never leaves the array. */
    RUN(a, 0xAFFF, 0x6007, 0x6108, 0xF155);
    CHECK(a.mem[0xFFF] == 7 && a.mem[0] == 8);
}

static void test_draw(void)
{
    Chip8 m;
    /* Font glyph 0 at (0, 0): the 4 x 5 ring. */
    RUN(m, 0x6000, 0xF029, 0xD015);
    CHECK(lit(&m, 0, 0) && lit(&m, 3, 0) && !lit(&m, 1, 1) && lit(&m, 0, 1) && !lit(&m, 4, 0));
    CHECK(m.v[0xF] == 0);
    /* The same again erases it and sets VF. */
    RUN(m, 0x6000, 0xF029, 0xD015, 0xD015);
    CHECK(!lit(&m, 0, 0) && m.v[0xF] == 1);
    /* 00E0 clears. */
    RUN(m, 0x6000, 0xF029, 0xD015, 0x00E0);
    CHECK(!lit(&m, 0, 0));
    /* The start wraps round the screen, the rest is cut at the edge (the quirk). */
    RUN(m, 0x6040, 0x6121, 0xF029, 0xD015); /* x = 64 is 0, y = 33 is 1 */
    CHECK(lit(&m, 0, 1) && lit(&m, 3, 1) && lit(&m, 0, 5));
    RUN(m, 0x603E, 0x611E, 0xF029, 0xD015); /* x = 62, y = 30: 2 columns, 2 rows */
    CHECK(lit(&m, 62, 30) && lit(&m, 63, 30) && lit(&m, 62, 31) && !lit(&m, 0, 30) && !lit(&m, 0, 0));
    CHECK(m.v[0xF] == 0);
    /* Zero rows draw nothing. */
    RUN(m, 0x6000, 0xF029, 0xD010);
    CHECK(m.fb[0] == 0);
}

static void test_keys_timers_and_waiting(void)
{
    Chip8 m;
    prog(&m, P(0x6003, 0xE09E, 0x6101, 0x6102), 4);
    run(&m, 2);
    CHECK(m.pc == 0x204); /* EX9E: key 3 is up, no skip */
    prog(&m, P(0x6003, 0xE09E, 0x6101, 0x6102), 4);
    chip8_key(&m, 3, 1);
    run(&m, 2);
    CHECK(m.pc == 0x206); /* down: skip */
    prog(&m, P(0x6003, 0xE0A1, 0x6101, 0x6102), 4);
    run(&m, 2);
    CHECK(m.pc == 0x206); /* EXA1: up, skip */
    chip8_key(&m, 3, 1);
    chip8_key(&m, 3, 0);
    chip8_key(&m, 99, 1); /* not a key */
    CHECK(m.keys == 0);
    /* FX0A repeats until a key is down, then VX is that key. */
    prog(&m, P(0xF50A, 0x6101), 2);
    run(&m, 3);
    CHECK(m.pc == 0x200 && m.v[5] == 0);
    chip8_key(&m, 0xB, 1);
    run(&m, 1);
    CHECK(m.pc == 0x202 && m.v[5] == 0xB);
    /* FX15, FX07 and FX18, and the timers count down at 60 Hz and stop at 0. */
    prog(&m, P(0x6003, 0x6103, 0xF015, 0xF118, 0xF207), 5);
    run(&m, 5);
    CHECK(m.dt == 3 && m.st == 3 && m.v[2] == 3 && chip8_beeping(&m));
    chip8_timers(&m);
    CHECK(m.dt == 2 && m.st == 2);
    chip8_timers(&m);
    chip8_timers(&m);
    chip8_timers(&m);
    CHECK(m.dt == 0 && m.st == 0 && !chip8_beeping(&m));
    /* A frame is CHIP8_CYCLES_PER_FRAME instructions and one tick. */
    prog(&m, P(0x6005, 0xF015, 0x1204), 3);
    CHECK(chip8_frame(&m) == CHIP8_OK);
    CHECK(m.dt == 4); /* set by instruction 2, ticked once at the end of the frame */
    /* 10 instructions a frame, 600 a second: twelve increments of V1, ten of them run. */
    prog(&m, P(0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101, 0x7101), 12);
    CHECK(chip8_frame(&m) == CHIP8_OK && m.v[1] == 10 && CHIP8_CYCLES_PER_FRAME == 10);
    /* The error of an instruction stops the frame. */
    prog(&m, P(0x5011), 1);
    CHECK(chip8_frame(&m) == CHIP8_BAD_OPCODE && m.dt == 0);
}

static void test_unknown_instructions(void)
{
    static const uint16_t bad[] = {0x5001, 0x5FF9, 0x8008, 0x800F, 0x9001, 0xE000, 0xE0A0, 0xF000, 0xF0FF,
                                   0xF01F, 0xF056};
    Chip8 m;
    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        prog(&m, &bad[i], 1);
        CHECK(run(&m, 1) == CHIP8_BAD_OPCODE && m.pc == 0x200);
    }
    CHECK(*chip8_error_text(CHIP8_BAD_OPCODE) != '\0' && *chip8_error_text(CHIP8_STACK) != '\0');
}

static void test_save(void)
{
    Chip8 m, back, other;
    uint8_t buf[CHIP8_SAVE_SIZE + 8], copy[CHIP8_SAVE_SIZE];
    size_t n;
    prog(&m, P(0x6005, 0xF015, 0xA300, 0xF033, 0xC1FF, 0xF029, 0xD015, 0x1200), 8);
    for (int i = 0; i < 5; i++)
        CHECK(chip8_frame(&m) == CHIP8_OK);
    chip8_key(&m, 4, 1);
    n = chip8_serialise(&m, buf, sizeof buf);
    CHECK(n == CHIP8_SAVE_SIZE);
    CHECK(chip8_serialise(&m, buf, CHIP8_SAVE_SIZE - 1) == 0);
    chip8_reset(&back, 7);
    CHECK(chip8_restore(&back, buf, n) == 0);
    CHECK(memcmp(back.mem, m.mem, sizeof m.mem) == 0 && memcmp(back.v, m.v, sizeof m.v) == 0);
    CHECK(back.pc == m.pc && back.i == m.i && back.sp == m.sp && back.dt == m.dt && back.st == m.st);
    CHECK(back.rng == m.rng && back.rom_crc == m.rom_crc && back.rom_len == m.rom_len);
    CHECK(memcmp(back.fb, m.fb, sizeof m.fb) == 0 && chip8_display_hash(&back) == chip8_display_hash(&m));
    CHECK(back.keys == 0); /* the keys are not part of a save */
    /* The restored machine goes on exactly as the one that was saved. */
    other = m;
    other.keys = 0;
    for (int i = 0; i < 30; i++) {
        CHECK(chip8_frame(&back) == CHIP8_OK && chip8_frame(&other) == CHIP8_OK);
    }
    CHECK(memcmp(&back, &other, sizeof back) == 0);
    /* A damaged save is refused and leaves the machine as it was. */
    memcpy(copy, buf, sizeof copy);
    for (size_t at = 0; at < sizeof copy; at += 97) {
        copy[at] ^= 0x40;
        chip8_reset(&other, 9);
        CHECK(chip8_restore(&other, copy, sizeof copy) == -1);
        CHECK(other.pc == 0x200 && other.rng == 9);
        copy[at] ^= 0x40;
    }
    CHECK(chip8_restore(&other, buf, n - 1) == -1);
    CHECK(chip8_restore(&other, buf, 0) == -1);
    /* Values no machine holds are refused even when the checksum fits: sp 17 and a pixel of 2. */
    memcpy(copy, buf, sizeof copy);
    copy[5 + 4096 + 16 + 4] = 17;
    {
        uint32_t crc = chip8_crc32(copy, sizeof copy - 4);
        for (int k = 0; k < 4; k++)
            copy[sizeof copy - 4 + k] = (uint8_t)(crc >> (8 * k));
    }
    CHECK(chip8_restore(&other, copy, sizeof copy) == -1);
}

/* The glyph of cell (col, row) of the self-test rows: 0 to 15, or -1 when it is not a glyph. */
static int digit(const Chip8 *m, int col, int row)
{
    for (int g = 0; g < 16; g++) {
        int same = 1;
        for (int y = 0; y < 5 && same; y++)
            for (int x = 0; x < 4; x++)
                if (lit(m, col * 5 + x, row * 6 + y) != ((m->mem[g * 5 + y] >> (7 - x)) & 1))
                    same = 0;
        if (same)
            return g;
    }
    return -1;
}

/* A row of the self-test as hex digits ("-" for a cell that is not a glyph), `cells` long. */
static void row_text(const Chip8 *m, int row, int cells, char *out)
{
    for (int c = 0; c < cells; c++) {
        int d = digit(m, c, row);
        out[c] = d < 0 ? '-' : "0123456789ABCDEF"[d];
    }
    out[cells] = '\0';
}

static void frames(Chip8 *m, int n)
{
    for (int i = 0; i < n; i++)
        CHECK(chip8_frame(m) == CHIP8_OK);
}

/* Runs `n` frames; after each, the field below the self-test (rows 18 to 31) holds one whole box. */
static void box_frames(Chip8 *m, int n)
{
    for (int i = 0; i < n; i++) {
        int count = 0;
        CHECK(chip8_frame(m) == CHIP8_OK);
        for (int p = 18 * CHIP8_W; p < CHIP8_H * CHIP8_W; p++)
            count += m->fb[p];
        if (count != 40) {
            fprintf(stderr, "test-core: frame %d of %d shows %d lit pixels in the box's field, not 40\n", i,
                    n, count);
            failures++;
            return;
        }
    }
}

static void test_rom(const char *path)
{
    Chip8 m;
    uint8_t rom[CHIP8_MAX_ROM + 1];
    char row[16];
    size_t n;
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "test-core: no ROM at %s (make builds it from rom/test.ch8.hex)\n", path);
        failures++;
        return;
    }
    n = fread(rom, 1, sizeof rom, f);
    fclose(f);
    CHECK(n > 0 && n <= CHIP8_MAX_ROM);
    chip8_reset(&m, 1);
    CHECK(chip8_load(&m, rom, n) == 0);

    /* The self-test: after 60 frames it waits for a key, and the screen shows every answer. */
    frames(&m, 60);
    row_text(&m, 0, 12, row);
    CHECK(strcmp(row, "81210E3F9561") == 0);
    row_text(&m, 1, 12, row);
    CHECK(strcmp(row, "214567156970") == 0);
    row_text(&m, 2, 7, row);
    CHECK(strcmp(row, "A100956") == 0);
    /* The display, exactly: the answers, and nothing else yet (the box waits for a key). */
    CHECK(m.mem[m.pc] == 0xF4 && m.mem[m.pc + 1] == 0x0A); /* waiting at its FX0A */
    CHECK(chip8_display_hash(&m) == 0xC22C935Bu);
    CHECK(m.fb[18 * CHIP8_W + 28] == 0);

    /* A key: its digit is drawn after the self-test's last one, then the box appears at (28, 18). */
    chip8_key(&m, 7, 1);
    frames(&m, 3);
    chip8_key(&m, 7, 0);
    frames(&m, 3);
    row_text(&m, 2, 8, row);
    CHECK(strcmp(row, "A1009567") == 0);
    CHECK(m.v[0xA] == 28 && m.v[0xB] == 18 && lit(&m, 28, 18) && lit(&m, 35, 25));
    CHECK(!lit(&m, 27, 18) && !lit(&m, 36, 18));

    /* The keys move the box, one pixel about 15 times a second, and it stops at the edges of its
     * field. After every frame the field holds exactly one whole box (40 lit pixels): the ROM
     * never lets a frame show it erased or drawn twice. */
    chip8_key(&m, 6, 1);
    box_frames(&m, 30);
    CHECK(m.v[0xA] > 28 && m.v[0xA] < 40 && m.v[0xB] == 18);
    box_frames(&m, 400);
    CHECK(m.v[0xA] == 56 && lit(&m, 63, 18) && lit(&m, 56, 18) && !lit(&m, 55, 18));
    chip8_key(&m, 6, 0);
    chip8_key(&m, 4, 1);
    box_frames(&m, 400);
    CHECK(m.v[0xA] == 0 && lit(&m, 0, 18) && !lit(&m, 8, 18));
    chip8_key(&m, 4, 0);
    chip8_key(&m, 8, 1);
    box_frames(&m, 100);
    CHECK(m.v[0xB] == 24 && lit(&m, 0, 31) && !lit(&m, 0, 17));
    chip8_key(&m, 8, 0);
    chip8_key(&m, 2, 1);
    box_frames(&m, 100);
    CHECK(m.v[0xB] == 18 && lit(&m, 0, 18) && !lit(&m, 0, 17));
    chip8_key(&m, 2, 0);
    /* Without a key it stands still, and key 5 beeps while it is down, for 3 frames after. */
    {
        uint32_t still = chip8_display_hash(&m);
        int beeped = 0;
        box_frames(&m, 30);
        CHECK(chip8_display_hash(&m) == still && !chip8_beeping(&m));
        chip8_key(&m, 5, 1);
        for (int i = 0; i < 10; i++) {
            frames(&m, 1);
            beeped |= chip8_beeping(&m);
        }
        CHECK(beeped);
        chip8_key(&m, 5, 0);
        frames(&m, 30);
        CHECK(!chip8_beeping(&m));
    }
}

int main(int argc, char **argv)
{
    test_reset_and_load();
    test_flow();
    test_registers_and_alu();
    test_index_random_and_memory();
    test_draw();
    test_keys_timers_and_waiting();
    test_unknown_instructions();
    test_save();
    test_rom(argc > 1 ? argv[1] : "tests/test.ch8");
    if (failures) {
        fprintf(stderr, "test-core: %d check(s) FAILED\n", failures);
        return 1;
    }
    printf("test-core: ok\n");
    return 0;
}
