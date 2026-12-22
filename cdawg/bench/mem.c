// mem.c - memory-system kernels; the kernel is chosen with -DK=n.  Prints cycles for the timed region only.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64;
#define N (1 << 17)                       // 1 MiB arrays: twice the L2
static u64 a[N], b[N], c[N];
extern volatile u64 tohost;
static u64 cyc(void) { u64 t; __asm__ volatile("fence; csrr %0, mcycle" : "=r"(t)); return t; }
static void putch(char ch) { *(volatile char *)0x10000000 = ch; }
static void putn(u64 v) { char s[24]; int i = 0; do s[i++] = '0' + v % 10; while (v /= 10); while (i) putch(s[--i]); }
static u64 rnd(u64 *s) { *s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17; return *s; }
int main(void) {
  u64 s = 88172645463325252ul, sum = 0, t0;
  __asm__ volatile("" : : "r"(a), "r"(b), "r"(c) : "memory");   // the compiler must assume the arrays were written
#if K == 0                                // sequential triad: prefetchers
  t0 = cyc(); for (int i = 0; i < N; i++) a[i] = b[i] + 3 * c[i];
#elif K == 1                              // 256-byte stride: stride prefetcher
  t0 = cyc(); for (int j = 0; j < 4; j++) for (int i = j; i < N; i += 32) sum += b[i];
#elif K == 2                              // independent random loads: parallel misses (the index must not come from a chain)
  t0 = cyc(); for (u64 i = 0; i < 16384; i++) sum += b[i * 0x9e3779b97f4a7c15ul >> 47];
#else                                     // dependent random loads: nothing can help, sets the baseline
  for (int i = 0; i < 16384; i++) a[i * 8] = i;
  for (int i = 16383; i > 0; i--) { u64 j = rnd(&s) % i, t = a[i * 8]; a[i * 8] = a[j * 8]; a[j * 8] = t; }
  t0 = cyc(); u64 p = 0; for (int i = 0; i < 16384; i++) p = a[p * 8]; sum = p;
#endif
  __asm__ volatile("" : : "r"(a), "r"(sum) : "memory");
  putn(cyc() - t0); putch('\n');
  tohost = 1; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 8192\nstk:\n.text\n");
