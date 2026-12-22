// boot_test.c - stands in for Linux to test the boot path: started as firmware, it checks the device tree, then goes to supervisor mode
// with virtual memory on, takes timer interrupts, and reads a line from the serial port through the interrupt controller
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32; typedef volatile unsigned char vu8; typedef volatile u32 vu32;
#define UART ((vu8*)0x10000000)
#define PLIC(o) (*(vu32*)(0xc000000L + (o)))
#define W(c, v) asm volatile("csrw " #c ", %0" :: "r"((u64)(v)))
#define S(c, v) asm volatile("csrs " #c ", %0" :: "r"((u64)(v)))
#define TICK 5000
asm(".section boot, \"ax\"; .globl _start; _start: la sp, stack_top; j start; .text");
static u64 root[512] __attribute__((aligned(4096)));
static volatile int ticks, n; static volatile char line[80];
static void puts_(const char* s) { for (; *s; s++) { while (!(UART[5] & 0x20)); UART[0] = *s; } }
static void fail(const char* s) { puts_("boot test FAILED: "); puts_(s); puts_("\n"); for (;;); }
static u64 now(void) { u64 t; asm volatile("rdtime %0" : "=r"(t)); return t; }
static __attribute__((interrupt("machine"), aligned(4))) void mtrap(void) { fail("machine trap"); }
static __attribute__((interrupt("supervisor"), aligned(4))) void strap(void) {
  u64 c; asm volatile("csrr %0, scause" : "=r"(c));
  if (c == (1UL << 63 | 5)) { ticks++; asm volatile("csrw 0x14d, %0" :: "r"(now() + TICK)); }
  else if (c == (1UL << 63 | 9)) {
    u32 s = PLIC(0x201004); if (s != 10) fail("wrong interrupt source");
    if ((UART[2] & 0xf) != 4) fail("no receive interrupt in the serial port");
    while (UART[5] & 1) if (n < 79) line[n++] = UART[0];
    PLIC(0x201004) = s; }
  else fail("supervisor trap");
}
static void smode(void) {
  for (u64 i = 0; i < 4; i++) root[i] = i << 28 | (i < 2 ? 0xc7 : 0xcf);       // 1 GiB pages, addresses unchanged
  W(satp, 8UL << 60 | (u64)root >> 12); asm volatile("sfence.vma");
  W(stvec, strap);
  UART[3] = 0x80; UART[0] = 2; UART[1] = 0; UART[3] = 3;                       // speed setting: must not be printed
  UART[7] = 0x5a; if (UART[7] != 0x5a) fail("scratch register");
  UART[4] = 0x1a; if ((UART[6] & 0xf0) != 0x90) fail("loop back"); UART[4] = 3;
  UART[2] = 1; if (UART[2] != 0xc1) fail("interrupt identification");
  PLIC(40) = 1; PLIC(0x2080) = 1 << 10; PLIC(0x201000) = 0; UART[1] = 1;
  asm volatile("csrw 0x14d, %0" :: "r"(now() + TICK)); S(sie, 0x220); S(sstatus, 2);
  puts_("CDAWG boot test\nlogin: ");
  while (!n || line[n - 1] != '\n') asm volatile("wfi");
  line[n - 1] = 0; puts_((char*)line); puts_("\n");
  while (ticks < 20) asm volatile("wfi");
  puts_("boot test passed\n"); for (;;) asm volatile("wfi");
}
void start(u64 hart, u32* dt) {
  W(mtvec, mtrap);
  if (hart) fail("hart number"); if (*dt != 0xedfe0dd0) fail("no device tree");
  W(pmpaddr0, -1UL >> 10); W(pmpcfg0, 0x1f); W(mideleg, 0x222); W(mcounteren, 7); asm volatile("csrs 0x30a, %0" :: "r"(1UL << 63));
  W(mepc, smode); asm volatile("csrc mstatus, %0" :: "r"(0x1800)); S(mstatus, 0x800);
  asm volatile("mret");
}
