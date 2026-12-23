// scale.c - the same work done by one core and by H cores that share the L2.  Prints the cycles of each part.
// matrix: read shared data, write apart.  triad: more data than fits in L2, limited by memory.  sums: small private work, then one
// atomic.  counter: nothing but atomics on one line.  handoff: a lock and the data it protects, passed around.
// taken: the matrix again, but each core takes the next row when it is free, so that a faster core does more of them.
// usage: run_scale.sh
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64;
#define NH 4
#define LINE __attribute__((aligned(64)))
asm(".section .text.init, \"ax\"; .globl _start; _start: csrr a0, mhartid; la sp, stacks; addi t1, a0, 1; slli t1, t1, 14; add sp, sp, t1; j main; .text");
volatile u64 tohost __attribute__((section(".tohost"), aligned(64)));
char stacks[NH << 14] __attribute__((aligned(16)));
static void out(char c) { *(volatile char*)0x10000000 = c; }
static void puts_(const char* s) { while (*s) out(*s++); }
static void num(u64 v) { char b[20]; int n = 0; do b[n++] = '0' + v % 10; while (v /= 10); while (n) out(b[--n]); }
static u64 cyc(void) { u64 t; asm volatile("fence; csrr %0, mcycle" : "=r"(t)); return t; }
static struct { u64 v; } LINE cnt, sense, lock, shared[2], next;
static void barrier(int h, int n, u64* m) { u64 s = *m ^= 1; if (__atomic_add_fetch(&cnt.v, 1, __ATOMIC_SEQ_CST) == (u64)n) { cnt.v = 0; __atomic_store_n(&sense.v, s, __ATOMIC_RELEASE); } else while (__atomic_load_n(&sense.v, __ATOMIC_ACQUIRE) != s); }
#define M 48
#define TR (1 << 18)
static int A[M][M] LINE, B[M][M] LINE, C[M][M] LINE;
static void part(int k, int h, int n) {
  if (k == 0) for (int i = h; i < M; i += n) for (int j = 0; j < M; j++) { int s = 0; for (int q = 0; q < M; q++) s += A[i][q] * B[q][j]; C[i][j] = s; }
  if (k == 1) { u64 *a = (u64*)0x82000000, *b = a + TR, *c = b + TR; for (int i = TR / n * h; i < TR / n * (h + 1); i++) a[i] = b[i] + 3 * c[i]; }
  if (k == 2) for (int i = h; i < 256; i += n) { u64 s = i; for (int j = 0; j < 200; j++) s = s * 5 + (s >> 7); __atomic_fetch_add(&shared[0].v, s, __ATOMIC_RELAXED); }
  if (k == 3) for (int i = h; i < 4000; i += n) __atomic_fetch_add(&shared[1].v, 1, __ATOMIC_RELAXED);
  if (k == 5) for (u64 i; (i = __atomic_fetch_add(&next.v, 1, __ATOMIC_RELAXED)) < M; ) for (int j = 0; j < M; j++) { int s = 0; for (int q = 0; q < M; q++) s += A[i][q] * B[q][j]; C[i][j] = s; }
  if (k == 4) for (int i = h; i < 1000; i += n) { while (__atomic_exchange_n(&lock.v, 1, __ATOMIC_ACQUIRE)) while (*(volatile u64*)&lock.v); for (int j = 0; j < 8; j++) ((volatile int*)C[0])[j]++; __atomic_store_n(&lock.v, 0, __ATOMIC_RELEASE); }
}
void main(int h) {
  static const char* W[6] = {"matrix", "triad", "sums", "counter", "handoff", "taken"}; u64 m = 0;
  if (h >= H) for (;;);
  if (!h) for (int i = 0; i < M; i++) for (int j = 0; j < M; j++) { A[i][j] = i * 7 + j; B[i][j] = i - j * 3; }      // written, or the compiler knows they are 0
  for (int k = 0; k < 6; k++) { barrier(h, H, &m); u64 t = cyc(); part(k, h, H); barrier(h, H, &m); t = cyc() - t; if (!h) { puts_(W[k]); out(' '); num(t); out('\n'); } }
  barrier(h, H, &m); if (!h) tohost = 1; for (;;);
}
