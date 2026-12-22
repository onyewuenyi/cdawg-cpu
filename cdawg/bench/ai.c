// ai.c - small stand-ins for AI serving work; -DK=n selects one.  Compiled with and without the vector extension.
// The arrays hold small whole numbers, so sums are exact in any order and both versions must print the same check value.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32; typedef unsigned char u8; typedef signed char s8;
extern volatile u64 tohost;
static void putch(char ch) { *(volatile char *)0x10000000 = ch; }
static void putn(u64 v) { char s[24]; int i = 0; do s[i++] = '0' + v % 10; while (v /= 10); while (i) putch(s[--i]); }
static void puts_(const char *s) { while (*s) putch(*s++); }
#define A __attribute__((aligned(4096)))
#define NI __attribute__((noinline))
static u64 mix(u64 i) { i *= 0x9e3779b97f4a7c15ul; return i ^ i >> 29; }
#if K == 0 || K == 1 || K == 2 || K == 3
#if K == 0
#define NAME "prefill, int8"                      // many tokens reuse weights that fit in the L1
typedef s8 T; typedef int S;
#define R 64
#define C 256
#define TOK 16
#elif K == 1
#define NAME "prefill, fp16"
typedef _Float16 T; typedef float S;
#define R 32
#define C 256
#define TOK 4
#elif K == 2
#define NAME "decode, int8"                       // one token reads every weight once: 768 KiB, one and a half times the L2
typedef s8 T; typedef int S;
#define R 768
#define C 1024
#define TOK 1
#else
#define NAME "decode, fp32"
typedef float T; typedef float S;
#define R 256
#define C 768
#define TOK 1
#endif
static T w[R][C] A, x[TOK][C] A; static S y[TOK][R] A;
static void init(void) { for (int i = 0; i < R; i++) for (int j = 0; j < C; j++) w[i][j] = (i + j & 7) - 3; for (int i = 0; i < TOK; i++) for (int j = 0; j < C; j++) x[i][j] = (i ^ j) & 3; }
#ifdef DOT                                        // vdot4a.vv (Zvdot4a8i, draft): each 32-bit lane adds four products of bytes
static NI S dot(const T *p, const T *q, int n) {
  int t; long vl;
  __asm__ volatile("vsetvli %0, zero, e32, m4, ta, ma; vmv.v.i v8, 0" : "=r"(vl) : : "v8", "v9", "v10", "v11");
  for (n /= 4; n > 0; n -= vl, p += 4 * vl, q += 4 * vl)
    __asm__ volatile("vsetvli %0, %1, e32, m4, tu, ma; vle32.v v16, (%2); vle32.v v20, (%3); .insn r 0x57, 2, 0x59, x8, x20, x16"
                     : "=&r"(vl) : "r"((long)n), "r"(p), "r"(q) : "memory", "v8", "v9", "v10", "v11", "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23");
  __asm__ volatile("vsetvli %1, zero, e32, m4, ta, ma; vmv.s.x v4, zero; vredsum.vs v4, v8, v4; vmv.x.s %0, v4" : "=r"(t), "=&r"(vl) : : "v4");
  return t; }
#else
static NI S dot(const T *p, const T *q, int n) { S t = 0; for (int i = 0; i < n; i++) t += (S)p[i] * (S)q[i]; return t; }
#endif
static NI void run(void) { for (int t = 0; t < TOK; t++) for (int i = 0; i < R; i++) y[t][i] = dot(w[i], x[t], C); }
static u64 check(void) { u64 s = 0; for (int t = 0; t < TOK; t++) for (int i = 0; i < R; i++) s = s * 31 + (u32)(int)y[t][i]; return s; }
#elif K == 4
#define NAME "attention over KV cache"            // one new token against 384 old ones: 768 KiB, read once
#define L 384
#define D 256
static float k[L][D] A, v[L][D] A, q[D] A, o[D] A;
static void init(void) { for (int i = 0; i < L; i++) for (int j = 0; j < D; j++) { k[i][j] = (i + j) & 1; v[i][j] = (i ^ j) & 3; } for (int j = 0; j < D; j++) q[j] = j & 1; }
static NI float dot(const float *p, const float *r, int n) { float t = 0; for (int i = 0; i < n; i++) t += p[i] * r[i]; return t; }
static NI void axpy(float *restrict d, const float *restrict p, float a, int n) { for (int i = 0; i < n; i++) d[i] += a * p[i]; }
static NI void run(void) { for (int i = 0; i < L; i++) axpy(o, v[i], dot(k[i], q, D), D); }
static u64 check(void) { u64 s = 0; for (int j = 0; j < D; j++) s = s * 31 + (u64)o[j]; return s; }
#elif K == 5 || K == 6
#define ROWS (1 << 18)                            // 16 MiB of 64-byte rows
#define N 8192
#if K == 5
#define NAME "embedding lookup"
#else
#define NAME "embedding lookup, 4K pages"         // the same through 4,096 page-table entries, twice the second-level TLB
static u64 pt[3][512] A, leaf[8][512] A;
#endif
static float e[ROWS][16] A, o[16] A; static u32 id[N] A; static float (*tab)[16];
static void init(void) {
  for (int i = 0; i < N; i++) { id[i] = mix(i) >> 20 & (ROWS - 1); e[id[i]][id[i] & 15] = id[i] & 7; }      // the other rows stay zero
  tab = e;
#if K == 6                                        // machine mode, with data accesses translated through mstatus.MPRV
  __asm__ volatile("csrw pmpaddr0, %0; csrw pmpcfg0, %1" : : "r"(-1ul), "r"(0x1ful));
  pt[0][0] = 0xef; pt[0][2] = 0x20000000ul | 0xef; pt[0][1] = (u64)pt[1] >> 2 | 1;
  for (int i = 0; i < 8; i++) pt[1][i] = (u64)leaf[i] >> 2 | 1;
  for (int i = 0; i < 4096; i++) leaf[i >> 9][i & 511] = ((u64)e + i * 4096ul) >> 2 | 0xcf;
  __asm__ volatile("csrc mstatus, %0; csrs mstatus, %1; csrw satp, %2; sfence.vma; csrs mstatus, %3"
                   : : "r"(0x1800ul), "r"(0x800ul), "r"(8ul << 60 | (u64)pt[0] >> 12), "r"(0x20000ul) : "memory");
  tab = (void *)0x40000000ul;
#endif
}
static NI void add(float *restrict d, const float *restrict p) { for (int j = 0; j < 16; j++) d[j] += p[j]; }
static NI void run(void) { for (int i = 0; i < N; i++) add(o, tab[id[i]]); }
static u64 check(void) { u64 s = 0; for (int j = 0; j < 16; j++) s = s * 31 + (u64)o[j]; return s; }
#elif K == 7
#define NAME "tokenizer"                          // longest match against a hashed vocabulary
#define V 4096
#define TXT 8192
static struct { u64 key; u32 len, tok; } h[4 * V] A; static u8 txt[TXT + 16] A; static u32 out[TXT]; static int nout;
static u64 word(int i, int *len) { u64 m = mix(i + 1), r = 0; *len = 1 + (m >> 40 & 7); for (int j = 0; j < *len; j++) r |= (u64)('a' + (m >> 5 * j & 31) % 26) << 8 * j; return r; }
static u32 slot(u64 k, int len) { return mix(k + len) >> 30 & (4 * V - 1); }
static void init(void) {
  int len, p = 0;
  for (int i = 0; i < V + 26; i++) { u64 k = i < 26 ? 'a' + (u64)i : word(i, &len); if (i < 26) len = 1; u32 s = slot(k, len);
    while (h[s].len && (h[s].key != k || h[s].len != len)) s = (s + 1) & (4 * V - 1); if (!h[s].len) { h[s].key = k; h[s].len = len; h[s].tok = i; } }
  for (int i = 0; p < TXT - 8; i++) { u64 k = word(26 + (mix(i * 7 + 3) >> 25) % V, &len); for (int j = 0; j < len; j++) txt[p++] = k >> 8 * j; }
  while (p < TXT) txt[p++] = 'a';
}
static NI void run(void) {
  for (int p = 0; p < TXT;) { u64 x = 0; for (int j = 7; j >= 0; j--) x = x << 8 | txt[p + j];
    for (int len = TXT - p < 8 ? TXT - p : 8; len; len--) { u64 k = len == 8 ? x : x & ((1ul << 8 * len) - 1); u32 s = slot(k, len);
      while (h[s].len && (h[s].key != k || h[s].len != len)) s = (s + 1) & (4 * V - 1);
      if (h[s].len) { out[nout++] = h[s].tok; p += len; break; } } } }
static u64 check(void) { u64 s = nout; for (int i = 0; i < nout; i++) s = s * 31 + out[i]; return s; }
#elif K == 9
#define NAME "prefill, fp32, four tokens at once"  // how matrix libraries do it: every step feeds many separate sums
#define R 64
#define C 256
#define TOK 16
static float w[C][R] A, x[TOK][C] A, y[TOK][R] A;
static void init(void) { for (int j = 0; j < C; j++) for (int i = 0; i < R; i++) w[j][i] = (i + j & 7) - 3; for (int i = 0; i < TOK; i++) for (int j = 0; j < C; j++) x[i][j] = (i ^ j) & 3; }
#ifdef __riscv_vector
#include <riscv_vector.h>
static NI void run(void) {
  long vl = __riscv_vsetvl_e32m2(8);
  for (int t = 0; t < TOK; t += 4) for (int i = 0; i < R; i += vl) {
    vfloat32m2_t a = __riscv_vfmv_v_f_f32m2(0, vl), b = a, c = a, d = a;
    for (int j = 0; j < C; j++) { vfloat32m2_t v = __riscv_vle32_v_f32m2(&w[j][i], vl);
      a = __riscv_vfmacc_vf_f32m2(a, x[t][j], v, vl); b = __riscv_vfmacc_vf_f32m2(b, x[t + 1][j], v, vl); c = __riscv_vfmacc_vf_f32m2(c, x[t + 2][j], v, vl); d = __riscv_vfmacc_vf_f32m2(d, x[t + 3][j], v, vl); }
    __riscv_vse32_v_f32m2(&y[t][i], a, vl); __riscv_vse32_v_f32m2(&y[t + 1][i], b, vl); __riscv_vse32_v_f32m2(&y[t + 2][i], c, vl); __riscv_vse32_v_f32m2(&y[t + 3][i], d, vl); } }
#else
static NI void run(void) { for (int t = 0; t < TOK; t++) for (int j = 0; j < C; j++) for (int i = 0; i < R; i++) y[t][i] += x[t][j] * w[j][i]; }
#endif
static u64 check(void) { u64 s = 0; for (int t = 0; t < TOK; t++) for (int i = 0; i < R; i++) s = s * 31 + (u32)(int)y[t][i]; return s; }
#else
#define NAME "graph search"                       // breadth first, 32,768 nodes of 32 bytes, 4 random edges each
#define N 32768
static struct { u32 first, dist; u64 pad[3]; } n[N] A; static u32 edge[4 * N] A, que[N]; static int tail;
static void init(void) { for (int i = 0; i < N; i++) { n[i].first = 4 * i; for (int j = 0; j < 4; j++) edge[4 * i + j] = mix(4 * i + j) >> 22 & (N - 1); } }
static NI void run(void) { n[0].dist = 1; que[tail++] = 0;
  for (int i = 0; i < tail; i++) { u32 u = que[i], f = n[u].first, d = n[u].dist + 1; for (int j = 0; j < 4; j++) { u32 t = edge[f + j]; if (!n[t].dist) { n[t].dist = d; que[tail++] = t; } } } }
static u64 check(void) { u64 s = tail; for (int i = 0; i < N; i++) s += (u64)n[i].dist * (i & 15); return s; }
#endif
int main(void) {
  u64 t0, t1, i0, i1; init();
#ifdef DOT
  __asm__ volatile("csrwi 0x7c0, 1");                     // allow the draft dot-product instructions
#endif
  *(volatile char *)0x10000007 = 1;                       // the simulator's statistics cover only the timed part
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t0), "=r"(i0)); run();
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t1), "=r"(i1));
  *(volatile char *)0x10000007 = 2; __asm__ volatile("fence");
  puts_(NAME); puts_(": "); putn(t1 - t0); puts_(" cycles "); putn(i1 - i0); puts_(" instructions\ncheck "); putn(check()); putch('\n');
  tohost = 1; for (;;); }
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x2200\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
