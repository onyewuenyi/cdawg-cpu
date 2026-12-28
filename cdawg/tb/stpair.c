// stpair.c - neighbouring stores that share one address operation (stpair_t) and go into the cache together (lsu, dr_two): every size, up
// and down, at any alignment, with an address that comes late, behind a store that misses, overwritten at once, and read back by loads
// that take their data from one store, from both, or ran too early.  Then with translation: across pages that lie elsewhere, are not
// mapped, may not be written, are not cached or belong to a device, and next to a protected line.  There the test finds out which of the two stores
// should fault, and compares the address, the cause and what has reached memory.  Then under interrupts, and to device registers.
// Ends with tohost = 1, or 2 * (failing step) + 1.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned char u8;
extern volatile u64 tohost;
extern u64 tr[8];                                             // the last trap: mepc, mcause, mtval; where to go on; the first store; interrupts, their distance
static u64 seed = 0x9e3779b97f4a7c15ul;
static u64 rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
static void fail(int n) { tohost = 2 * n + 1; for (;;); }

#define PG 4096ul
#define COLD (1 << 18)
static u8 mem[9 * PG] __attribute__((aligned(4096))), shadow[9 * PG];     // what the stores write, and what should be there
static u8 cold[COLD] __attribute__((aligned(64)));                        // more than the first-level cache holds
static u64 pt[3][512] __attribute__((aligned(4096)));

// the older store writes a at p + o1, the younger one b at p + o2
#define EACH(M, k, S1, S2, sz, ra, rb) \
  M(4 * k + 0, S1 " " ra ", 0(t1)\n" S2 " " rb ", " #sz "(t1)\n", 0, sz, sz)   M(4 * k + 1, S1 " " ra ", " #sz "(t1)\n" S2 " " rb ", 0(t1)\n", sz, 0, sz) \
  M(4 * k + 2, S1 " " ra ", -" #sz "(t1)\n" S2 " " rb ", 0(t1)\n", -sz, 0, sz) M(4 * k + 3, S1 " " ra ", 0(t1)\n" S2 " " rb ", -" #sz "(t1)\n", 0, -sz, sz)
#define ALL(M) EACH(M, 0, "sb", "sb", 1, "%[a]", "%[b]") EACH(M, 1, "sh", "sh", 2, "%[a]", "%[b]") EACH(M, 2, "sw", "sw", 4, "%[a]", "%[b]") \
  EACH(M, 3, "sd", "sd", 8, "%[a]", "%[b]") EACH(M, 4, "fsh", "fsh", 2, "ft0", "ft1") EACH(M, 5, "fsw", "fsw", 4, "ft0", "ft1") \
  EACH(M, 6, "fsd", "fsd", 8, "ft0", "ft1") EACH(M, 7, "sd", "fsd", 8, "%[a]", "ft1")
#define INFO(n, two, o1, o2, sz) {o1, o2, sz},
static const signed char info[32][3] = {ALL(INFO)};

#define IF(bit, body) "andi t2, %[fl], " #bit "\n beqz t2, 1f\n" body "\n1:\n"
#define LATE IF(1, "mul t1, t1, %[one]\n mul t1, t1, %[one]")
// loads of a byte of each, of eight bytes around each, and from the middle
#define RUN(n, two, o1, o2, sz) case n: __asm__ volatile( \
  "fmv.d.x ft0, %[a]\n fmv.d.x ft1, %[b]\n mv t1, %[p]\n" LATE IF(2, "sd zero, (%[c])") two IF(4, "sw %[c], (t1)") \
  "lbu %[v], " #o1 "(%[p])\n lbu %[w], " #o2 "(%[p])\n ld %[x], -8(%[p])\n ld %[y], (%[p])\n ld %[z], -4(%[p])\n" \
  : [v]"=&r"(v), [w]"=&r"(w), [x]"=&r"(x), [y]"=&r"(y), [z]"=&r"(z) : [a]"r"(a), [b]"r"(b), [p]"r"(p), [c]"r"(c), [fl]"r"(fl), [one]"r"(1ul) \
  : "t1", "t2", "ft0", "ft1", "memory"); break;
// with the rights of supervisor mode, by MPRV.  A trap goes on at 9
#define TRY(n, two, o1, o2, sz) case n: __asm__ volatile( \
  "fmv.d.x ft0, %[a]\n fmv.d.x ft1, %[b]\n mv t1, %[p]\n la t0, 9f\n sd t0, 24(%[t])\n la t0, 5f\n sd t0, 32(%[t])\n" IF(8, "sfence.vma") \
  "csrw mstatus, %[on]\n" LATE ".option push\n.option norvc\n5:\n" two ".option pop\n9: csrw mstatus, %[off]\n" \
  : : [a]"r"(a), [b]"r"(b), [p]"r"(p), [t]"r"(tr), [fl]"r"(fl), [one]"r"(1ul), [on]"r"(ms | 1ul << 17 | 1ul << 11), [off]"r"(ms) \
  : "t0", "t1", "t2", "ft0", "ft1", "memory"); break;

static u64 get(const u8* s) { u64 r = 0; for (int i = 7; i >= 0; i--) r = r << 8 | s[i]; return r; }
static void put(u8* s, u64 v, int n) { for (int i = 0; i < n; i++) s[i] = (u8)(v >> 8 * i); }

static void plain(int r) {
  u64 a = rnd(), b = rnd(), v = 0, w = 0, x = 0, y = 0, z = 0, fl = rnd() & 7; int n = (int)(rnd() & 31);
  u64 at = 64 + (rnd() & 1 ? rnd() % 1024 : 64 * (rnd() % 16) + 48 + rnd() % 24); u8* p = mem + at; u64 c = (u64)cold + (rnd() % COLD & ~63ul);
  switch (n) { ALL(RUN) }
  u8* s = shadow + at; const signed char* o = info[n];
  put(s + o[0], a, o[2]); put(s + o[1], b, o[2]); if (fl & 4) put(s, c, 4);
  if (v != s[o[0]] || w != s[o[1]] || x != get(s - 8) || y != get(s) || z != get(s - 4)) fail(r);
}

// virtual page -> page of mem, and what is special about it: 1 not mapped, 2 read only, 4 not cached, 8 not marked dirty
static const u8 to[10] = {0, 2, 0, 1, 3, 4, 5, 6, 7, 8}, kind[10] = {0, 0, 1, 0, 2, 4, 4, 0, 4, 8};
#define VBASE 0x40000000ul
#define GUARD 1024ul                                          // a line of page 0 that supervisor mode may only read
static int bad(u64 o) { return kind[o / PG] & 11 ? 15 : o / 64 == GUARD / 64 ? 7 : 0; }
static u64 ms;
static void spread(u64 o, u64 v, int n) { for (int i = 0; i < n; i++, o++) shadow[to[o / PG] * PG + o % PG] = (u8)(v >> 8 * i); }
static void vread(u8* d, u64 va, u64 n) {                     // through the translation, a byte at a time
  u64 e = va + n;
  __asm__ volatile("csrw mstatus, %3\n1: lbu t0, (%0)\n sb t0, (%1)\n addi %0, %0, 1\n addi %1, %1, 1\n bne %0, %2, 1b\n csrw mstatus, %4"
    : "+r"(va), "+r"(d) : "r"(e), "r"(ms | 1ul << 17 | 1ul << 11), "r"(ms) : "t0", "memory"); }

static void translated(int r) {
  u64 a = rnd(), b = rnd(), fl = rnd() & 9; int n = (int)(rnd() & 31), guard = rnd() % 4 == 0; const signed char* o = info[n]; int sz = o[2];
  // the pair around the border of two pages, or next to the guarded line; accesses to pages that are not cached have to be aligned
  u64 edge = guard ? GUARD + (rnd() & 64) : PG * (1 + rnd() % 9), at = edge - 16 + rnd() % 33;
  if (edge >= 4 * PG) at &= ~(u64)(sz - 1);
  u64 p = VBASE + at; int f = 0, cause = 0; u64 tv = 0;
  tr[1] = 0;
  switch (n) { ALL(TRY) }
  for (int k = 0; k < 2 && !f; k++) {                         // in order, until one of them should fault
    u64 q = at + (u64)(long)o[k], l = (q | 63) + 1;
    if (bad(q)) { f = k + 1; cause = bad(q); tv = VBASE + q; } else if (q + (u64)sz > l && bad(l)) { f = k + 1; cause = bad(l); tv = VBASE + l; }
    else spread(q, k ? b : a, sz);
  }
  if (tr[1] != (u64)cause || (f && (tr[0] != tr[4] + 4ul * (u64)(f - 1) || tr[2] != tv))) fail(r);
  for (u64 q = at - 9, m; q < at + 17; q = m) {               // up to the border, and from there
    u8 is[32]; m = q / PG == (at + 16) / PG ? at + 17 : (q / PG + 1) * PG; if (kind[q / PG] == 1) continue;
    vread(is, VBASE + q, m - q); for (u64 i = 0; i < m - q; i++) if (is[i] != shadow[to[q / PG] * PG + q % PG + i]) fail(r); }
}

// a below the border of two pages and b above it, in either order
static void across(u64 p, u64 a, u64 b, int down) {
  tr[1] = 0;
  __asm__ volatile("la t0, 9f\n sd t0, 24(%[t])\n csrw mstatus, %[on]\n beqz %[d], 1f\n sd %[b], (%[p])\n sd %[a], -8(%[p])\n j 9f\n"
    "1: sd %[a], -8(%[p])\n sd %[b], (%[p])\n .balign 4\n9: csrw mstatus, %[off]" : : [a]"r"(a), [b]"r"(b), [p]"r"(p), [t]"r"(tr), [d]"r"(down),
    [on]"r"(ms | 1ul << 17 | 1ul << 11), [off]"r"(ms) : "t0", "t1", "memory");
  if (tr[1]) fail(1500);
}

int main(void) {
  int r = 1;
  __asm__ volatile("csrr %0, mstatus" : "=r"(ms));
  for (; r <= 700; r++) plain(r);
  // Sv39: the pages of the table above at VBASE, and memory at its own place.  Protection: the guarded line, then everything
  for (int i = 0; i < 10; i++) pt[2][i] = ((u64)mem / PG + to[i]) << 10 | (kind[i] == 1 ? 0 : kind[i] == 2 ? 0xc3 : kind[i] == 8 ? 0x47 : 0xc7) | (kind[i] == 4 ? 1ul << 61 : 0);
  pt[1][0] = (u64)pt[2] / PG << 10 | 1; pt[0][1] = (u64)pt[1] / PG << 10 | 1; pt[0][2] = 0x80000000ul / PG << 10 | 0xcf;
  __asm__ volatile("csrw pmpaddr0, %0\n csrw pmpaddr1, %1\n csrw pmpcfg0, %2\n csrs menvcfg, %3\n csrw satp, %4\n sfence.vma" : :
    "r"(((u64)mem + GUARD) >> 2 | 7), "r"(~0ul >> 10), "r"(0x1f19ul), "r"(1ul << 62), "r"(8ul << 60 | (u64)pt[0] / PG) : "memory");
  for (; r <= 1500; r++) translated(r);
  // one store of the pair to memory and one to a device: the time to compare with begins a page, and the time ends one
  pt[2][16] = pt[2][19] = ((u64)mem / PG + 1) << 10 | 0xc7; pt[2][17] = 0x2004ul << 10 | 0xc7; pt[2][18] = 0x200bul << 10 | 0xc7;
  __asm__ volatile("sfence.vma" : : : "memory");
  for (int k = 0; k < 16; k++) {
    volatile u64 *cmp = (u64*)0x2004000, *now = (u64*)0x200bff8, *end = (u64*)(mem + 2 * PG - 8), *beg = (u64*)(mem + PG);
    u64 a = rnd(), b = rnd(), t = *now + 5000; *end = 0; *beg = 0;
    across(VBASE + 17 * PG, a, b, k & 1); if (*end != a || *cmp != b) fail(r);
    across(VBASE + 19 * PG, t, b, k & 1); if (*now - t > 2000 || *beg != b) fail(r);
  }
  // interrupts at any place between the stores
  volatile u64 *cmp = (u64*)0x2004000, *now = (u64*)0x200bff8; u8* q = mem + 5 * PG; u64 x = rnd();
  __asm__ volatile("csrw satp, zero\n sfence.vma" : : : "memory");
  tr[6] = 61; *cmp = *now + 200; __asm__ volatile("csrs mie, %0\n csrsi mstatus, 8" : : "r"(1ul << 7));
  for (int k = 0; k < 24; k++, tr[6] += 3) {
    for (u64 i = 0; i < 1024; i += 16) __asm__ volatile("sd %0, 8(%2)\n sd %1, (%2)\n sw %0, 1024(%2)\n sw %1, 1028(%2)" : : "r"(x + i), "r"(x ^ i), "r"(q + i) : "memory");
    for (u64 i = 0; i < 1024; i += 16) if (get(q + i + 8) != x + i || get(q + i) != (x ^ i) || get(q + i + 1024) != ((x + i) << 32 >> 32 | (x ^ i) << 32)) fail(r);
    x = rnd();
  }
  __asm__ volatile("csrci mstatus, 8" : : : "memory");
  if (tr[5] < 20) fail(r + 1);                                // hardly an interrupt came
  // two halves of a device register
  for (int k = 0; k < 8; k++) {
    u64 a = rnd(), b = rnd(), y;
    if (k & 1) __asm__ volatile("sw %0, (%2)\n sw %1, 4(%2)" : : "r"(a), "r"(b), "r"(cmp) : "memory");
    else __asm__ volatile("sw %1, 4(%2)\n sw %0, (%2)" : : "r"(a), "r"(b), "r"(cmp) : "memory");
    y = *cmp; if (y != (a << 32 >> 32 | b << 32)) fail(r + 2);
  }
  tohost = 1; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x6600\n csrs mstatus, t0\n la t0, trap\n csrw mtvec, t0\n call main\n"
        ".balign 4\ntrap: csrw mscratch, t0\n csrr t0, mcause\n bltz t0, 1f\n"
        " la t0, tr\n csrr t1, mepc\n sd t1, 0(t0)\n csrr t1, mcause\n sd t1, 8(t0)\n csrr t1, mtval\n sd t1, 16(t0)\n ld t1, 24(t0)\n jr t1\n"
        // the timer: again after tr[6] cycles
        "1: la t0, tr\n sd t1, 56(t0)\n ld t1, 40(t0)\n addi t1, t1, 1\n sd t1, 40(t0)\n li t1, 0x200bff8\n ld t1, (t1)\n ld t0, 48(t0)\n add t1, t1, t0\n"
        " li t0, 0x2004000\n sd t1, (t0)\n la t0, tr\n ld t1, 56(t0)\n csrr t0, mscratch\n mret\n"
        ".section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n.bss\n.balign 16\n.globl tr\ntr: .skip 64\n.skip 65536\nstk:\n.text\n");
