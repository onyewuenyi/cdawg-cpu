// mp.c - several cores at once: memory ordering patterns, atomics and locks, shared lines, accesses that cross lines, cache-block
// operations, lines replaced in L2, code written by another core, interrupts between LR and SC.  Self-checking; tohost = 1 or the number of the failed test * 2 + 1.
// The checking models judge every load and store besides.  Prints how often an outcome appeared that only weak ordering allows.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32; typedef unsigned char u8;
#ifndef N
#define N 300
#endif
#ifndef SEED
#define SEED 1
#endif
#define NH 4
#define LINE __attribute__((aligned(64)))
#define FENCE asm volatile("fence rw, rw" ::: "memory")
#define RD(x) (*(volatile __typeof__(x)*)&(x))
#define SEL(a, b) (*(volatile u64*)(k ? &a.v : &b.v))
asm(".section .text.init, \"ax\"; .globl _start; _start: li t0, 0x6600; csrs mstatus, t0; csrwi menvcfg, 0; li t0, 0xf0; csrs menvcfg, t0; csrr a0, mhartid; la sp, stacks; addi t1, a0, 1; slli t1, t1, 14;"
    "add sp, sp, t1; csrr t0, mtvec; bnez t0, 1f; la t0, trap; csrw mtvec, t0; 1: j main; .align 2;"      // run_irq.sh has its own handlers
    "trap: addi sp, sp, -16; sd t0, 0(sp); sd t1, 8(sp); csrr t0, mcause; bgez t0, 1f; csrr t0, mhartid; slli t0, t0, 2; li t1, 0x2000000; add t0, t0, t1;"
    "sw x0, 0(t0); lw t1, 0(t0); ld t0, 0(sp); ld t1, 8(sp); addi sp, sp, 16; mret; 1: li a0, 99; j fail; .text");
volatile u64 tohost __attribute__((section(".tohost"), aligned(64)));
u8 stacks[NH << 14] __attribute__((aligned(16)));
static void out(char c) { *(volatile u8*)0x10000000 = c; }
static void puts_(const char* s) { while (*s) out(*s++); }
static void num(u64 v) { char b[20]; int n = 0; do b[n++] = '0' + v % 10; while (v /= 10); while (n) out(b[--n]); }
void fail(u64 t) { tohost = t << 1 | 1; for (;;); }
#define CHECK(t, c) do { if (!(c)) fail(t); } while (0)
static struct { u64 v; } LINE bar[2], sense;
static void barrier(void) {                       // all cores leave together, give or take
  static struct { u64 v; } LINE mine[NH]; u64 h; asm("csrr %0, mhartid" : "=r"(h));
  u64 s = mine[h].v ^= 1;
  if (__atomic_add_fetch(&bar[0].v, 1, __ATOMIC_SEQ_CST) == NH) { bar[0].v = 0; __atomic_store_n(&sense.v, s, __ATOMIC_RELEASE); }
  else while (__atomic_load_n(&sense.v, __ATOMIC_ACQUIRE) != s);
}
static u64 rnd(u64* s) { *s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17; return *s; }
static void wait_(u64 n) { while (n--) asm volatile("nop"); }

static struct { u64 v; } LINE c1, c2, c3, lock, x, y, z, w, res[NH][2]; static u64 weak[4];
static void counters(int h) {
  for (int i = 0; i < N; i++) {
    __atomic_fetch_add(&c1.v, h + 1, __ATOMIC_RELAXED);
    u64 a, b; do asm volatile("lr.d %0, (%2); addi %0, %0, 3; sc.d %1, %0, (%2)" : "=&r"(a), "=&r"(b) : "r"(&c2.v) : "memory"); while (b);
    while (__atomic_exchange_n(&lock.v, 1, __ATOMIC_ACQUIRE)) while (RD(lock.v)); c3.v = c3.v + 1; __atomic_store_n(&lock.v, 0, __ATOMIC_RELEASE);
  }
  barrier(); CHECK(1, c1.v == N * 10); CHECK(2, c2.v == 3 * N * NH); CHECK(3, c3.v == N * NH);
}
// ordering patterns: x, y, z, w are zero at the start of each round; res holds what each core read
#define ROUND(body, check) for (int i = 0; i < N; i++) { barrier(); if (!h) { x.v = y.v = z.v = w.v = 0; } barrier(); wait_(rnd(s) & 15); body; barrier(); if (!h) { check; } }
static void patterns(int h, u64* s) {
  int k = h & 1; u64 r0 = 0, r1 = 0;
  // message passing, twice at once
  ROUND(if (h == 0) { x.v = 1; FENCE; RD(y.v) = 1; } else if (h == 1) { r0 = RD(y.v); FENCE; r1 = RD(x.v); CHECK(4, !(r0 && !r1)); }
        else if (h == 2) { z.v = 1; asm volatile("fence w, w"); RD(w.v) = 1; } else { r0 = RD(w.v); asm volatile("fence r, r"); r1 = RD(z.v); CHECK(5, !(r0 && !r1)); }, )
  // store buffering: with fences one of the two must see the other; without, both may miss
  ROUND(if (h < 2) { SEL(y, x) = 1; FENCE; res[k][0].v = SEL(x, y); }, CHECK(6, res[0][0].v || res[1][0].v))
  ROUND(if (h < 2) { SEL(y, x) = 1; res[k][0].v = SEL(x, y); }, weak[0] += !res[0][0].v && !res[1][0].v)
  // load buffering
  ROUND(if (h < 2) { res[k][0].v = SEL(x, y); FENCE; SEL(y, x) = 1; }, CHECK(7, !(res[0][0].v && res[1][0].v)))
  // two readers must agree on the order of two independent writes
  ROUND(if (h == 0) RD(x.v) = 1; else if (h == 1) RD(y.v) = 1; else { r0 = SEL(y, x); FENCE; r1 = SEL(x, y); res[h][0].v = r0 && !r1; }, CHECK(8, !(res[2][0].v && res[3][0].v)))
  // the same without fences between the reads: allowed, but this core keeps loads in order
  ROUND(if (h == 0) RD(x.v) = 1; else if (h == 1) RD(y.v) = 1; else { r0 = SEL(y, x); r1 = SEL(x, y); res[h][0].v = r0 && !r1; }, weak[1] += res[2][0].v && res[3][0].v)
  // two writes each, in opposite order
  ROUND(if (h < 2) { SEL(y, x) = 1; FENCE; SEL(x, y) = 2; }, CHECK(9, !(x.v == 1 && y.v == 1)))
  // one location never goes back; the first load of a pair is made slow by a division so that the second runs first
  barrier(); if (!h) x.v = 0; barrier();
  for (int i = 1; i < 4 * N; i++) if (!h) { RD(x.v) = i; wait_(i & 7); }
    else { u64 a, b; asm volatile("divu t0, %3, %4; add t0, t0, %2; ld %0, 0(t0); ld %1, 0(%2)" : "=&r"(a), "=&r"(b) : "r"(&x.v), "r"(3UL), "r"(7UL + i) : "t0", "memory"); CHECK(10, a <= b); }
}
static u8 mix[4096] LINE; static u8 big[NH][8] LINE;
static void sharing(int h, u64* s) {
  barrier();
  for (int i = 0; i < 4 * N; i++) { int o = (rnd(s) % (sizeof mix / 4)) * 4 + h; mix[o] = i; CHECK(11, RD(mix[o]) == (u8)i); }       // a byte each in every word
  // 8-byte accesses that cross from line to line: the two writers share the line between them, the readers all of them
  static u8 edge[NH * 16 + 192] LINE; u64 v = h, *p = (u64*)(edge + 60 + (h & 1) * 64), *q = (u64*)(edge + 60);
  for (int i = 0; i < N; i++) {
    v = v * 5 + 1;
    if (h < 2) { asm volatile("sd %0, 0(%1)" :: "r"(v), "r"(p) : "memory"); u64 g; asm volatile("ld %0, 0(%1)" : "=r"(g) : "r"(p)); CHECK(12, g == v); }
    else { u64 g; asm volatile("ld %0, 0(%1)" : "=r"(g) : "r"(q)); __atomic_fetch_add((u32*)(edge + (h == 2 ? 48 : 72)), 1, __ATOMIC_RELAXED); }
  }
  barrier(); CHECK(13, *(u32*)(edge + 48) == N && *(u32*)(edge + 72) == N);
}
static u64 zone[NH][32] LINE;
static void blocks(int h, u64* s) {               // cache-block operations and vector copies on lines that others use
  for (int i = 0; i < N; i++) {
    u64 r = rnd(s); u64* p = zone[r % NH]; int o = 4 * h + (r >> 8 & 3), l = (r >> 12 & 1) * 16;
    __atomic_fetch_add(&p[o + l], 1, __ATOMIC_RELAXED);
    if ((r >> 16 & 7) == 0) asm volatile(".insn i 0x0f, 2, x0, %0, 2" :: "r"(p + l) : "memory");           // flush
    if ((r >> 16 & 7) == 1) asm volatile(".insn i 0x0f, 2, x0, %0, 1" :: "r"(p + l) : "memory");           // clean
    if ((r >> 16 & 7) == 2) asm volatile("vsetivli x0, 4, e64, m2, ta, ma; vle64.v v2, (%0); vse64.v v2, (%1)" :: "r"(p + l), "r"(big[h]) : "memory", "v2", "v3");
  }
  u64 t = 0; barrier(); for (int a = 0; a < NH; a++) for (int b = 0; b < 32; b++) t += zone[a][b]; CHECK(14, t == N * NH); barrier();
  static u64 zl[2][8] LINE;                        // clear a line under a lock while others read it
  for (int i = 0; i < N / 4; i++) {
    while (__atomic_exchange_n(&lock.v, 1, __ATOMIC_ACQUIRE)); for (int b = 0; b < 8; b++) CHECK(15, zl[0][b] == 0);
    for (int b = 0; b < 8; b++) zl[0][b] = h + 1; asm volatile(".insn i 0x0f, 2, x0, %0, 4" :: "r"(zl[0]) : "memory"); __atomic_store_n(&lock.v, 0, __ATOMIC_RELEASE); }
}
static void evict(int h, u64* s) {                // more lines than an L2 set has ways, all of the same set, written by all
  volatile u64* base = (u64*)0x82000000; const u64 step = 8192 * 64 / 8;
  for (int i = 0; i < N; i++) { u64 r = rnd(s); __atomic_fetch_add(&base[(r % 12) * step + 1], 1, __ATOMIC_RELAXED); base[(r >> 8) % 12 * step + 2 + h] = i; CHECK(16, base[(r >> 8) % 12 * step + 2 + h] == i); }
  barrier(); u64 t = 0; for (int k = 0; k < 12; k++) t += base[k * step + 1]; CHECK(17, t == N * NH);
}
static void code(int h) {
  static u32 f[16] LINE; static struct { u64 v; } LINE go;
  for (int i = 1; i <= N / 4; i++) {
    int m = i & 3; barrier();
    if (h == m) { f[0] = i << 20 | 0x513; f[1] = 0x8067; FENCE; }                                          // li a0, i; ret
    barrier(); asm volatile("fence.i"); CHECK(18, ((int (*)(void))f)() == i);
  }
}
// interrupts from other cores between LR and SC.  The handler does no SC of its own, so the reservation may live on, as MRET allows, but
// only while no other core has written the counter
static void traps(int h, u64* s) {
  static struct { u64 v; } LINE c; asm volatile("csrsi mie, 8; csrsi mstatus, 8");
  for (int i = 0; i < 4 * N; i++) {
    ((volatile u32*)0x2000000)[(h + 1 + rnd(s) % (NH - 1)) % NH] = 1; wait_(rnd(s) & 31);
    u64 a, b; do asm volatile("lr.d %0, (%2); addi %0, %0, 1; nop; nop; nop; nop; nop; nop; sc.d %1, %0, (%2)" : "=&r"(a), "=&r"(b) : "r"(&c.v) : "memory"); while (b);
  }
  barrier(); asm volatile("csrci mstatus, 8"); CHECK(19, c.v == 4 * N * NH);
}
void main(u64 h) {
  u64 s = 0x1234567 * (h + 1) + 99 * SEED;
  if (h >= NH) for (;;);
  barrier(); counters(h); barrier(); patterns(h, &s); barrier(); sharing(h, &s); barrier(); blocks(h, &s); barrier(); evict(h, &s); barrier(); code(h); barrier(); traps(h, &s); barrier();
  if (!h) { puts_("weak outcomes: store buffering "); num(weak[0]); puts_(", unfenced readers "); num(weak[1]); puts_("\n"); tohost = 1; }
  for (;;);
}
