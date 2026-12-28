// irqloop.c - loops that only an interrupt ends.  All their instructions are done by the time they are the oldest, and for a while the core
// took an interrupt only in front of one that was not: it never came.  Each loop has to be left soon after the timer's time.
// Then the other side of it: an instruction that has had its effect when the interrupt comes must not run again after it.
// Ends with tohost = 1, or 2 * (failing loop or check + 1) + 1.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64;
extern volatile u64 tohost;
static u64 buf[8];
#define NOW (*(volatile u64*)0x200bff8)
// the handler goes on at 2, with interrupts off
#define LOOP(n, body) { \
  *(volatile u64*)0x2004000 = NOW + 300; \
  __asm__ volatile("la t0, 2f\n csrw mscratch, t0\n csrsi mstatus, 8\n1:\n" body "\n j 1b\n2:" : : [b]"r"(buf) : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "memory"); \
  u64 late = NOW - *(volatile u64*)0x2004000; if (late > 200) { tohost = 2 * (n + 1) + 1; for (;;); } }
#define FAIL(n) { tohost = 2 * ((n) + 1) + 1; for (;;); }
static volatile u64 cnt, irqs;
extern char again[];
// Under a storm of interrupts: an atomic, a swap with a CSR and a vector instruction of the serial unit, which work on the only copy, and
// a claim from the interrupt controller, whose reading takes the interrupt away (the UART's, source 10, which this core has switched off)
static void once(void) {
  u64 a = 5, bad = 0, lost = 0, v, n = 2000; volatile unsigned* claim = (unsigned*)0xc200004;
  *(volatile unsigned*)0xc000028 = 1; *(volatile unsigned*)0xc002000 = 1 << 10; *(volatile unsigned char*)0x10000001 = 2;
  __asm__ volatile("csrw mtvec, %0\n csrwi sscratch, 9\n vsetivli zero, 4, e32, m1, ta, ma\n vmv.v.i v8, 0" : : "r"(again));
  *(volatile u64*)0x2004000 = NOW + 50;
  __asm__ volatile("csrsi mstatus, 8");
  for (u64 i = 0; i < n; i++) {
    __asm__ volatile("amoadd.d zero, %[one], (%[c])\n csrrw %[a], sscratch, %[a]\n vsaddu.vi v8, v8, 1" : [a]"+r"(a) : [one]"r"(1ul), [c]"r"(&cnt) : "memory");
    bad |= a != (i & 1 ? 5 : 9);
    unsigned src = *claim; lost += src != 10; *claim = 10;
  }
  __asm__ volatile("csrci mstatus, 8\n vmv.x.s %0, v8" : "=r"(v));
  if (cnt != n) FAIL(8)
  if (bad) FAIL(9)
  if (v != n) FAIL(10)
  if (lost) FAIL(11)
  if (irqs < 200) FAIL(12)
}
int main(void) {
  __asm__ volatile("csrs mie, %0" : : "r"(1ul << 7));
  LOOP(0, "")
  LOOP(1, "addi t1, t1, 1")
  LOOP(2, "nop\n nop\n nop")
  LOOP(3, "addi t1, t1, 1\n addi t2, t2, 1\n xor t3, t1, t2")
  LOOP(4, "ld t1, (%[b])\n ld t2, 8(%[b])\n ld t3, 16(%[b])\n ld t4, 24(%[b])\n ld t5, 32(%[b])\n ld t6, 40(%[b])\n ld t1, 48(%[b])")
  LOOP(5, "sd t1, (%[b])\n ld t1, (%[b])\n addi t1, t1, 1")
  LOOP(6, "beqz zero, 3f\n nop\n3: mul t1, t1, t2")
  LOOP(7, "vsetvli t1, zero, e8, m4, ta, ma\n vadd.vi v8, v8, 1\n vle8.v v4, (%[b])")
  once();
  tohost = 1; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x6600\n csrs mstatus, t0\n la t0, trap\n csrw mtvec, t0\n call main\n"
        ".balign 4\ntrap: csrr t0, mscratch\n jr t0\n"
        // counts, and sets the next interrupt 40 to 103 cycles ahead
        ".balign 4\nagain: sd t0, -8(sp)\n sd t1, -16(sp)\n sd t2, -24(sp)\n la t0, irqs\n ld t1, (t0)\n addi t1, t1, 1\n sd t1, (t0)\n"
        " li t2, 0x9e3779b1\n mul t1, t1, t2\n srli t1, t1, 20\n andi t1, t1, 63\n li t0, 0x200bff8\n ld t2, (t0)\n add t1, t1, t2\n addi t1, t1, 40\n"
        " li t0, 0x2004000\n sd t1, (t0)\n ld t0, -8(sp)\n ld t1, -16(sp)\n ld t2, -24(sp)\n mret\n"
        ".section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n.bss\n.balign 16\n.skip 4096\nstk:\n.text\n");
