// kernels.c - small programs that stress different parts of the core; -DK=n selects one
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32; typedef unsigned char u8;
extern volatile u64 tohost;
static void putch(char ch) { *(volatile char *)0x10000000 = ch; }
static void putn(u64 v) { char s[24]; int i = 0; do s[i++] = '0' + v % 10; while (v /= 10); while (i) putch(s[--i]); }
static void puts_(const char *s) { while (*s) putch(*s++); }
static u64 seed = 88172645463325252ul;
static u64 rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
#if K == 0
#define NAME "sort"
static u32 a[2048];
static void qs(int l, int r) { while (l < r) { u32 p = a[(l + r) / 2]; int i = l, j = r;
  while (i <= j) { while (a[i] < p) i++; while (a[j] > p) j--; if (i <= j) { u32 t = a[i]; a[i++] = a[j]; a[j--] = t; } }
  if (j - l < r - i) { qs(l, j); l = i; } else { qs(i, r); r = j; } } }
static void init(void) { for (int i = 0; i < 2048; i++) a[i] = rnd(); }
static int run(void) { qs(0, 2047); return 0; }
static int check(void) { for (int i = 1; i < 2048; i++) if (a[i-1] > a[i]) return 1; return 0; }
#elif K == 1
#define NAME "tree search"
static struct n { u32 k; struct n *c[2]; } t[1024]; static u64 found;
static void init(void) { for (int i = 0; i < 1024; i++) { t[i].k = rnd() & 4095; if (i) { struct n *p = t; for (;;) { int d = t[i].k > p->k; if (!p->c[d]) { p->c[d] = &t[i]; break; } p = p->c[d]; } } } }
static int run(void) { for (int i = 0; i < 1500; i++) { u32 k = rnd() & 4095; struct n *p = t; while (p && p->k != k) p = p->c[k > p->k]; found += p != 0; } return 0; }
static int check(void) { return found == 0 || found >= 1500; }
#elif K == 2
#define NAME "interpreter"
static u8 prog[64]; static u64 acc;
static void init(void) { for (int i = 0; i < 63; i++) prog[i] = rnd() % 7; prog[63] = 7; }
static int run(void) { static void *op[8] = {&&o0, &&o1, &&o2, &&o3, &&o4, &&o5, &&o6, &&o7}; u64 x = 1, n = 0; u8 *p = prog;
#define NEXT goto *op[*p++]
  NEXT; o0: x += 3; NEXT; o1: x ^= x << 5; NEXT; o2: x -= 7; NEXT; o3: x = x * 5; NEXT; o4: x >>= 1; NEXT; o5: x |= 1; NEXT; o6: x = ~x; NEXT;
  o7: if (++n < 400) { p = prog; NEXT; } acc = x; return 0; }
static int check(void) { u64 x = 1; for (int n = 0; n < 400; n++) for (int i = 0; i < 63; i++) switch (prog[i]) { case 0: x += 3; break; case 1: x ^= x << 5; break;
  case 2: x -= 7; break; case 3: x = x * 5; break; case 4: x >>= 1; break; case 5: x |= 1; break; default: x = ~x; } return x != acc; }
#elif K == 3
#define NAME "sieve"
static u8 s[16384]; static int cnt;
static void init(void) {}
static int run(void) { cnt = 0; for (int i = 2; i < 16384; i++) if (!s[i]) { cnt++; for (int j = i + i; j < 16384; j += i) s[j] = 1; } return 0; }
static int check(void) { return cnt != 1900; }
#elif K == 4
#define NAME "matrix multiply"
#define N 28
static double a[N][N], b[N][N], c[N][N];
static void init(void) { for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) { a[i][j] = i + j; b[i][j] = i == j ? 2 : 0; } }
static int run(void) { for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) { double t = 0; for (int k = 0; k < N; k++) t += a[i][k] * b[k][j]; c[i][j] = t; } return 0; }
static int check(void) { for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) if (c[i][j] != 2 * (i + j)) return 1; return 0; }
#elif K == 5
#define NAME "string scan"
static char s[8192]; static u64 w, v;
static void init(void) { for (int i = 0; i < 8191; i++) { u64 r = rnd() % 20; s[i] = r < 4 ? ' ' : r < 6 ? '\n' : 'a' + r; } }
static int run(void) { int in = 0; for (int k = 0; k < 3; k++) for (char *p = s; *p; p++) { if (*p == ' ' || *p == '\n') in = 0; else { if (!in) w++; in = 1; if (*p == 'g' || *p == 'k' || *p == 'q') v++; } } return 0; }
static int check(void) { return w == 0 || v == 0; }
#else
#define NAME "integer chains"             // each round waits for the sum of the one before, while its loads and counters could run far ahead
#define N 4096
static u8 s[N]; static u64 d[N], r[4];
static void init(void) { for (int i = 0; i < N; i++) { s[i] = rnd(); d[i] = rnd(); } }
static u64 mix(u64 h) { for (int i = 0; i < N; i++) h = h * 5 + (h >> 7); return h; }
static u64 hash(const u8 *p) { u64 h = 7; for (int i = 0; i < N; i++) h = h * 31 + p[i]; return h; }
static u64 adler(const u8 *p) { u32 a = 1, b = 0; for (int i = 0; i < N; i++) { a += p[i]; b += a; } return (u64)b << 32 | a; }
static u64 carry(const u64 *p) { u64 m = 0, c = 0; for (int i = 0; i < N; i++) { u64 v = p[i] + c; c = (v >> 3) + (v & 7); m = v > m ? v : m; } return m + c; }
static int run(void) { for (int k = 0; k < 2; k++) { r[0] = mix(r[0] + 1); r[1] += hash(s); r[2] = adler(s); r[3] += carry(d); __asm__ volatile("" : : : "memory"); } return 0; }
static int check(void) { u32 a = 1, b = N; for (int i = 0; i < N; i++) { a += s[i]; b += (u32)(N - i) * s[i]; } return r[2] != ((u64)b << 32 | a); }
#endif
int main(void) {
  u64 t0, t1, i0, i1; init();
  *(volatile char *)0x10000007 = 1;                       // the simulator's statistics cover only the timed part
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t0), "=r"(i0)); run();
  __asm__ volatile("fence; csrr %0, mcycle; csrr %1, minstret" : "=r"(t1), "=r"(i1));
  *(volatile char *)0x10000007 = 2; __asm__ volatile("fence");
  puts_(NAME); putch(' '); putn(t1 - t0); puts_(" cycles "); putn(i1 - i0); puts_(" instructions\n");
  tohost = check() ? 3 : 1; for (;;); }
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x2000\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
