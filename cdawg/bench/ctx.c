// ctx.c - cost of switching between two address spaces that each touch 48 pages.
// Loads run translated through mstatus.MPRV.  -DFLUSH empties the TLBs at every switch, as a core without tags must.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64;
extern volatile u64 tohost;
#define P 48
static u64 pg[2 * P][512] __attribute__((aligned(4096))), pt[2][3][512] __attribute__((aligned(4096)));
static void putch(char ch) { *(volatile char *)0x10000000 = ch; }
static void putn(u64 v) { char s[24]; int i = 0; do s[i++] = '0' + v % 10; while (v /= 10); while (i) putch(s[--i]); }
int main(void) {
  u64 satp[2], t0, t1, sum = 0;
  __asm__ volatile("csrw pmpaddr0, %0; csrw pmpcfg0, %1" : : "r"(-1ul), "r"(0x1ful));
  for (int s = 0; s < 2; s++) {
    pt[s][0][2] = 0x20000000ul | 0xef;                                   // RAM, global
    pt[s][0][1] = (u64)pt[s][1] >> 2 | 1; pt[s][1][0] = (u64)pt[s][2] >> 2 | 1;
    for (int i = 0; i < P; i++) { pg[s * P + i][i] = s * 1000 + i; pt[s][2][i] = (u64)pg[s * P + i] >> 2 | 0xcf; }
    satp[s] = 8ul << 60 | (u64)(s + 1) << 44 | (u64)pt[s][0] >> 12;
  }
  __asm__ volatile("csrc mstatus, %0; csrs mstatus, %1; csrw satp, %2; sfence.vma; csrs mstatus, %3"
                   : : "r"(0x1800ul), "r"(0x800ul), "r"(satp[0]), "r"(0x20000ul) : "memory");
  __asm__ volatile("csrr %0, mcycle" : "=r"(t0));
  for (int n = 0; n < 200; n++) {
    __asm__ volatile("csrw satp, %0" : : "r"(satp[n & 1]) : "memory");
#ifdef FLUSH
    __asm__ volatile("sfence.vma" : : : "memory");
#endif
    for (int i = 0; i < P; i++) sum += *(volatile u64 *)(0x40000000ul + i * 4096 + i * 8);
  }
  __asm__ volatile("csrr %0, mcycle; csrc mstatus, %1" : "=&r"(t1) : "r"(0x20000ul) : "memory");
  putn((t1 - t0) / 200); putch('\n');
  tohost = sum == 100ul * (1000 * P + P * (P - 1)) ? 1 : 3; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 8192\nstk:\n.text\n");
