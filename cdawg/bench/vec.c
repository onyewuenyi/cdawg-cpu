// vec.c - data-parallel loops, compiled with and without the vector extension; -DK=n selects one
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32; typedef unsigned short u16; typedef unsigned char u8;
extern volatile u64 tohost;
static void putch(char ch) { *(volatile char *)0x10000000 = ch; }
static void putn(u64 v) { char s[24]; int i = 0; do s[i++] = '0' + v % 10; while (v /= 10); while (i) putch(s[--i]); }
static void puts_(const char *s) { while (*s) putch(*s++); }
#define A __attribute__((aligned(64)))
#define NI __attribute__((noinline))
#if K == 0
#define NAME "daxpy"
#define N 1000
static double x[N] A, y[N] A;
static NI void f(double *restrict q, const double *restrict p, double a, int n) { for (int i = 0; i < n; i++) q[i] += a * p[i]; }
static void init(void) { for (int i = 0; i < N; i++) { x[i] = i; y[i] = 1; } }
static void run(void) { for (int r = 0; r < 8; r++) f(y, x, 2.0, N); }
static int check(void) { for (int i = 0; i < N; i++) if (y[i] != 1 + 16.0 * i) return 1; return 0; }
#elif K == 1
#define NAME "float dot product"
#define N 1000
static float x[N] A, y[N] A; static float s;
static NI float f(const float *p, const float *q, int n) { float t = 0; for (int i = 0; i < n; i++) t += p[i] * q[i]; return t; }
static void init(void) { for (int i = 0; i < N; i++) { x[i] = i & 7; y[i] = 2; } }
static void run(void) { for (int r = 0; r < 8; r++) s += f(x, y, N); }
static int check(void) { return s != 8 * 2 * 3500.0f; }
#elif K == 2
#define NAME "copy bytes"
#define N 8000
static u8 x[N] A, y[N] A;
static NI void f(u8 *restrict d, const u8 *restrict p, int n) { for (int i = 0; i < n; i++) d[i] = p[i]; }
static void init(void) { for (int i = 0; i < N; i++) x[i] = i * 7; }
static void run(void) { for (int r = 0; r < 4; r++) f(y, x, N - r); }
static int check(void) { for (int i = 0; i < N; i++) if (y[i] != x[i]) return 1; return 0; }
#elif K == 3
#define NAME "byte differences"
#define N 4000
static u8 x[N] A, y[N] A; static u32 s;
static NI u32 f(const u8 *p, const u8 *q, int n) { u32 t = 0; for (int i = 0; i < n; i++) t += p[i] > q[i] ? p[i] - q[i] : q[i] - p[i]; return t; }
static void init(void) { for (int i = 0; i < N; i++) { x[i] = i; y[i] = i + (i & 1 ? 3 : -3); } }
static void run(void) { for (int r = 0; r < 4; r++) s += f(x, y, N); }
static int check(void) { u32 t = 0; for (int i = 0; i < N; i++) { int d = x[i] - y[i]; t += d < 0 ? -d : d; __asm__ volatile("" : "+r"(t)); } return s != 4 * t; }
#elif K == 4
#define NAME "integer matrix"
#define N 32
static int a[N][N] A, b[N][N] A, c[N][N] A;
static void init(void) { for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) { a[i][j] = i + j; b[i][j] = i == j ? 3 : 0; } }
static NI void run(void) { for (int i = 0; i < N; i++) for (int k = 0; k < N; k++) for (int j = 0; j < N; j++) c[i][j] += a[i][k] * b[k][j]; }
static int check(void) { for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) if (c[i][j] != 3 * (i + j)) return 1; return 0; }
#else
#define NAME "pixel blend"
#define N 4000
static u8 x[N] A, y[N] A, z[N] A;
static NI void f(u8 *restrict d, const u8 *restrict p, const u8 *restrict q, u16 w, int n) { for (int i = 0; i < n; i++) d[i] = (u16)(p[i] * w + q[i] * (u16)(256 - w)) >> 8; }
static void init(void) { for (int i = 0; i < N; i++) { x[i] = i; y[i] = i * 3; } }
static void run(void) { for (int r = 0; r < 4; r++) f(z, x, y, 77, N); }
static int check(void) { for (int i = 0; i < N; i++) { u32 t = x[i] * 77 + y[i] * 179; __asm__ volatile("" : "+r"(t)); if (z[i] != t >> 8) return 1; } return 0; }
#endif
int main(void) {
  u64 t0, t1, i0, i1; init();
  *(volatile char *)0x10000007 = 1;                       // the simulator's statistics cover only the timed part
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t0), "=r"(i0)); run();
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t1), "=r"(i1));
  *(volatile char *)0x10000007 = 2; __asm__ volatile("fence");
  puts_(NAME); putch(' '); putn(t1 - t0); puts_(" cycles "); putn(i1 - i0); puts_(" instructions\n");
  tohost = check() ? 3 : 1; for (;;); }
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x2200\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
