/* SPDX-License-Identifier: CC0-1.0 */
#include "chip8.h"

#include <string.h>

/* The built-in font: 16 glyphs of 4 x 5 pixels (0 to F), at 0x000, five bytes each. */
static const uint8_t FONT[80] = {
    0xF0, 0x90, 0x90, 0x90, 0xF0, /* 0 */ 0x20, 0x60, 0x20, 0x20, 0x70, /* 1 */
    0xF0, 0x10, 0xF0, 0x80, 0xF0, /* 2 */ 0xF0, 0x10, 0xF0, 0x10, 0xF0, /* 3 */
    0x90, 0x90, 0xF0, 0x10, 0x10, /* 4 */ 0xF0, 0x80, 0xF0, 0x10, 0xF0, /* 5 */
    0xF0, 0x80, 0xF0, 0x90, 0xF0, /* 6 */ 0xF0, 0x10, 0x20, 0x40, 0x40, /* 7 */
    0xF0, 0x90, 0xF0, 0x90, 0xF0, /* 8 */ 0xF0, 0x90, 0xF0, 0x10, 0xF0, /* 9 */
    0xF0, 0x90, 0xF0, 0x90, 0x90, /* A */ 0xE0, 0x90, 0xE0, 0x90, 0xE0, /* B */
    0xF0, 0x80, 0x80, 0x80, 0xF0, /* C */ 0xE0, 0x90, 0x90, 0x90, 0xE0, /* D */
    0xF0, 0x80, 0xF0, 0x80, 0xF0, /* E */ 0xF0, 0x80, 0xF0, 0x80, 0x80  /* F */
};

uint32_t chip8_crc32(const void *data, size_t len)
{
    uint32_t crc = 0xFFFFFFFFu;
    const uint8_t *p = data;
    for (size_t i = 0; i < len; i++) {
        crc ^= p[i];
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

void chip8_reset(Chip8 *m, uint32_t seed)
{
    memset(m, 0, sizeof *m);
    memcpy(m->mem, FONT, sizeof FONT);
    m->pc = CHIP8_PROGRAM;
    m->rng = seed ? seed : 1;
}

int chip8_load(Chip8 *m, const uint8_t *rom, size_t len)
{
    if (len == 0 || len > CHIP8_MAX_ROM)
        return -1;
    memcpy(m->mem + CHIP8_PROGRAM, rom, len);
    m->rom_len = (uint16_t)len;
    m->rom_crc = chip8_crc32(rom, len);
    return 0;
}

static uint8_t next_random(Chip8 *m)
{
    m->rng ^= m->rng << 13;
    m->rng ^= m->rng >> 17;
    m->rng ^= m->rng << 5;
    return (uint8_t)(m->rng >> 8);
}

/* DXYN: N rows from memory at I, xor-ed on at (VX, VY). The start wraps round the screen, the
 * rest of the sprite is cut at the edges (README: quirks). VF is 1 when a lit pixel went out. */
static void draw(Chip8 *m, unsigned x, unsigned y, unsigned rows)
{
    unsigned px = m->v[x] % CHIP8_W, py = m->v[y] % CHIP8_H;
    m->v[0xF] = 0;
    for (unsigned r = 0; r < rows && py + r < CHIP8_H; r++) {
        uint8_t bits = m->mem[(m->i + r) & (CHIP8_MEM - 1)];
        for (unsigned c = 0; c < 8 && px + c < CHIP8_W; c++) {
            uint8_t *pixel = &m->fb[(py + r) * CHIP8_W + px + c];
            if (bits & (0x80u >> c)) {
                if (*pixel)
                    m->v[0xF] = 1;
                *pixel ^= 1;
            }
        }
    }
}

/* The 8XYn family. VF is written last, so 8F.. with X = F gets the flag, not the result. */
static int alu(Chip8 *m, unsigned x, unsigned y, unsigned n)
{
    uint8_t vx = m->v[x], vy = m->v[y], flag = 0;
    unsigned sum;
    switch (n) {
    case 0x0: vx = vy; break;
    case 0x1: vx |= vy; break; /* VF is left alone (README: quirks) */
    case 0x2: vx &= vy; break;
    case 0x3: vx ^= vy; break;
    case 0x4:
        sum = (unsigned)vx + vy;
        flag = sum > 0xFF;
        vx = (uint8_t)sum;
        break;
    case 0x5: flag = vx >= vy; vx = (uint8_t)(vx - vy); break;
    case 0x6: flag = vx & 1u; vx = (uint8_t)(vx >> 1); break; /* VX in place: VY is not read */
    case 0x7: flag = vy >= vx; vx = (uint8_t)(vy - vx); break;
    case 0xE: flag = (vx >> 7) & 1u; vx = (uint8_t)(vx << 1); break;
    default: return CHIP8_BAD_OPCODE;
    }
    m->v[x] = vx;
    if (n >= 0x4)
        m->v[0xF] = flag;
    return CHIP8_OK;
}

static int fx(Chip8 *m, unsigned x, unsigned nn)
{
    unsigned k;
    switch (nn) {
    case 0x07: m->v[x] = m->dt; break;
    case 0x0A: /* waits for a key: the instruction repeats until one is down */
        if (!m->keys) {
            m->pc = (uint16_t)((m->pc - 2) & (CHIP8_MEM - 1));
        } else {
            for (k = 0; !(m->keys & (1u << k)); k++)
                ;
            m->v[x] = (uint8_t)k;
        }
        break;
    case 0x15: m->dt = m->v[x]; break;
    case 0x18: m->st = m->v[x]; break;
    case 0x1E: /* VF is not touched; I wraps round the 4096 bytes, so a save always holds a valid I */
        m->i = (uint16_t)((m->i + m->v[x]) & (CHIP8_MEM - 1));
        break;
    case 0x29: m->i = (uint16_t)((m->v[x] & 0xFu) * 5u); break;
    case 0x33:
        m->mem[m->i & (CHIP8_MEM - 1)] = m->v[x] / 100;
        m->mem[(m->i + 1) & (CHIP8_MEM - 1)] = m->v[x] / 10 % 10;
        m->mem[(m->i + 2) & (CHIP8_MEM - 1)] = m->v[x] % 10;
        break;
    case 0x55: /* V0 to VX out to memory; I stays (README: quirks) */
        for (k = 0; k <= x; k++)
            m->mem[(m->i + k) & (CHIP8_MEM - 1)] = m->v[k];
        break;
    case 0x65:
        for (k = 0; k <= x; k++)
            m->v[k] = m->mem[(m->i + k) & (CHIP8_MEM - 1)];
        break;
    default: return CHIP8_BAD_OPCODE;
    }
    return CHIP8_OK;
}

int chip8_cycle(Chip8 *m)
{
    uint16_t pc = m->pc & (CHIP8_MEM - 1);
    unsigned op = (unsigned)m->mem[pc] << 8 | m->mem[(pc + 1) & (CHIP8_MEM - 1)];
    unsigned x = (op >> 8) & 0xF, y = (op >> 4) & 0xF, n = op & 0xF, nn = op & 0xFF, nnn = op & 0xFFF;
    int err = CHIP8_OK;

    m->pc = (uint16_t)((pc + 2) & (CHIP8_MEM - 1));
    switch (op >> 12) {
    case 0x0:
        if (op == 0x00E0) {
            memset(m->fb, 0, sizeof m->fb);
        } else if (op == 0x00EE) {
            if (m->sp == 0)
                err = CHIP8_STACK;
            else
                m->pc = m->stack[--m->sp];
        } /* any other 0NNN called a routine of the first machines: nothing here */
        break;
    case 0x1: m->pc = (uint16_t)nnn; break;
    case 0x2:
        if (m->sp >= 16) {
            err = CHIP8_STACK;
        } else {
            m->stack[m->sp++] = m->pc;
            m->pc = (uint16_t)nnn;
        }
        break;
    case 0x3: if (m->v[x] == nn) m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1)); break;
    case 0x4: if (m->v[x] != nn) m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1)); break;
    case 0x5:
        if (n != 0)
            err = CHIP8_BAD_OPCODE;
        else if (m->v[x] == m->v[y])
            m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1));
        break;
    case 0x6: m->v[x] = (uint8_t)nn; break;
    case 0x7: m->v[x] = (uint8_t)(m->v[x] + nn); break; /* no carry flag */
    case 0x8: err = alu(m, x, y, n); break;
    case 0x9:
        if (n != 0)
            err = CHIP8_BAD_OPCODE;
        else if (m->v[x] != m->v[y])
            m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1));
        break;
    case 0xA: m->i = (uint16_t)nnn; break;
    case 0xB: m->pc = (uint16_t)((nnn + m->v[0]) & (CHIP8_MEM - 1)); break; /* V0, not VX */
    case 0xC: m->v[x] = (uint8_t)(next_random(m) & nn); break;
    case 0xD: draw(m, x, y, n); break;
    case 0xE:
        if (nn == 0x9E) {
            if (m->keys & (1u << (m->v[x] & 0xF)))
                m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1));
        } else if (nn == 0xA1) {
            if (!(m->keys & (1u << (m->v[x] & 0xF))))
                m->pc = (uint16_t)((m->pc + 2) & (CHIP8_MEM - 1));
        } else {
            err = CHIP8_BAD_OPCODE;
        }
        break;
    case 0xF: err = fx(m, x, nn); break;
    }
    if (err != CHIP8_OK)
        m->pc = pc; /* stopped at the instruction that failed */
    return err;
}

void chip8_timers(Chip8 *m)
{
    if (m->dt)
        m->dt--;
    if (m->st)
        m->st--;
}

int chip8_frame(Chip8 *m)
{
    for (int c = 0; c < CHIP8_CYCLES_PER_FRAME; c++) {
        int err = chip8_cycle(m);
        if (err != CHIP8_OK)
            return err;
    }
    chip8_timers(m);
    return CHIP8_OK;
}

void chip8_key(Chip8 *m, unsigned k, int down)
{
    if (k > 15)
        return;
    if (down)
        m->keys = (uint16_t)(m->keys | (1u << k));
    else
        m->keys = (uint16_t)(m->keys & ~(1u << k));
}

int chip8_beeping(const Chip8 *m)
{
    return m->st > 0;
}

uint32_t chip8_display_hash(const Chip8 *m)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < sizeof m->fb; i++)
        h = (h ^ m->fb[i]) * 16777619u;
    return h;
}

const char *chip8_error_text(int err)
{
    switch (err) {
    case CHIP8_OK: return "no error";
    case CHIP8_BAD_OPCODE: return "the program used an instruction CHIP-8 does not have";
    case CHIP8_STACK: return "the program returned with nowhere to return to, or called too deep";
    default: return "unknown error";
    }
}

/* The save layout, in order: "CH8S", version 1, memory, V0 to VF, I, PC, SP, the stack, DT, ST,
 * the random state, the program's CRC and length, the display, the CRC-32 of all before it. */
static const uint8_t MAGIC[5] = {'C', 'H', '8', 'S', 1};

static uint8_t *put(uint8_t *p, const void *src, size_t n)
{
    memcpy(p, src, n);
    return p + n;
}
static uint8_t *put16(uint8_t *p, uint16_t v)
{
    *p++ = (uint8_t)v;
    *p++ = (uint8_t)(v >> 8);
    return p;
}
static uint8_t *put32(uint8_t *p, uint32_t v)
{
    p = put16(p, (uint16_t)v);
    return put16(p, (uint16_t)(v >> 16));
}
static uint16_t get16(const uint8_t **p)
{
    uint16_t v = (uint16_t)((*p)[0] | (*p)[1] << 8);
    *p += 2;
    return v;
}
static uint32_t get32(const uint8_t **p)
{
    uint32_t lo = get16(p);
    return lo | (uint32_t)get16(p) << 16;
}

size_t chip8_serialise(const Chip8 *m, uint8_t *out, size_t cap)
{
    uint8_t *p = out;
    if (cap < CHIP8_SAVE_SIZE)
        return 0;
    p = put(p, MAGIC, sizeof MAGIC);
    p = put(p, m->mem, sizeof m->mem);
    p = put(p, m->v, sizeof m->v);
    p = put16(p, m->i);
    p = put16(p, m->pc);
    *p++ = m->sp;
    for (int k = 0; k < 16; k++)
        p = put16(p, m->stack[k]);
    *p++ = m->dt;
    *p++ = m->st;
    p = put32(p, m->rng);
    p = put32(p, m->rom_crc);
    p = put16(p, m->rom_len);
    p = put(p, m->fb, sizeof m->fb);
    p = put32(p, chip8_crc32(out, (size_t)(p - out)));
    return (size_t)(p - out);
}

int chip8_restore(Chip8 *m, const uint8_t *in, size_t len)
{
    Chip8 n;
    const uint8_t *p = in;
    if (len != CHIP8_SAVE_SIZE || memcmp(in, MAGIC, sizeof MAGIC) != 0)
        return -1;
    {
        const uint8_t *tail = in + len - 4;
        if (get32(&tail) != chip8_crc32(in, len - 4))
            return -1;
    }
    memset(&n, 0, sizeof n);
    p += sizeof MAGIC;
    memcpy(n.mem, p, sizeof n.mem);
    p += sizeof n.mem;
    memcpy(n.v, p, sizeof n.v);
    p += sizeof n.v;
    n.i = get16(&p);
    n.pc = get16(&p);
    n.sp = *p++;
    for (int k = 0; k < 16; k++)
        n.stack[k] = get16(&p);
    n.dt = *p++;
    n.st = *p++;
    n.rng = get32(&p);
    n.rom_crc = get32(&p);
    n.rom_len = get16(&p);
    memcpy(n.fb, p, sizeof n.fb);
    /* Whatever the file says, a machine never holds these. */
    if (n.sp > 16 || n.i >= CHIP8_MEM || n.pc >= CHIP8_MEM || n.rng == 0 || n.rom_len > CHIP8_MAX_ROM)
        return -1;
    for (int k = 0; k < 16; k++)
        if (n.stack[k] >= CHIP8_MEM)
            return -1;
    for (size_t k = 0; k < sizeof n.fb; k++)
        if (n.fb[k] > 1)
            return -1;
    *m = n;
    return 0;
}
