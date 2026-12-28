// irq_handler.S - starts a program that knows nothing of interrupts and serves those that irqgen.h makes.  See run_irq.sh
// The program must notice nothing but the time that is lost.  The handlers save what they use, and find room for the first registers in
// mtval, mtval2, stval and htval, because mscratch and sscratch may belong to the program.  The harness withdraws an interrupt itself.
//   timer: a lone MRET.  software, external for S: a few instructions, one of them a write to a device.  external: saves all registers,
//   overwrites them, lets other interrupts in, and does something that disturbs the rest of the core, such as a FENCE.I.
// The program runs in M-mode or, as under an operating system, in a lower mode with paging, or as the guest of a hypervisor (+irqmode).
// A program that does know can use the area of its core, 8 KiB each, the first at AREA:
//   +0  where the next handler returns to, once: for a loop that only an interrupt ends
//   +8  a bit for each exception that is to be skipped, 4 bytes.  Any other ends in a loop here, and the harness reports it
// A program with a trap vector of its own passes interrupts on: t0 into mtval, and a jump to the address stored 8 bytes before the old one.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#define HERE 0x87ff0000
#define AREA 0x87ff2000
#define MTVAL2 0x34b
#define HTVAL 0x643
// page tables: 4 KiB pages for the first 2 MiB, 2 MiB pages for the rest, 1 GiB for the devices; and those of the guest's memory
#define PT0 0x87ff4000
#define PT2 0x87ffa000
#define PT1 0x87ffb000
#define GPT 0x87ffc000
  .option norvc
  .option norelax
  .globl _start, irq_prog
irq_prog: .dword 0, 0, 0              // written by the harness: where the program starts, the seed, and the mode it runs in

// the seed chooses: a table of vectors or one address; interrupts for S, and some exceptions, delegated to S or not
_start:
  la t0, irq_prog
  ld t1, 8(t0)
  andi t2, t1, 1
  la t3, mvec
  or t3, t3, t2
  csrw mtvec, t3
  la t3, svec
  or t3, t3, t2
  csrw stvec, t3
  andi t2, t1, 2
  beqz t2, 1f
  li t3, 0x222
  csrw mideleg, t3
1:
  andi t2, t1, 4
  beqz t2, 1f
  li t3, 0xb224                       // illegal instruction, load access fault, call from S, page faults
  csrw medeleg, t3
1:
  li t3, 0xaaa
  csrw mie, t3
  csrsi mstatus, 2
  ld t2, 16(t0)
  ld t0, 0(t0)
  bnez t2, 1f
  csrsi mstatus, 8
  jr t0

// lower modes, t2: 1 S, 2 U, 3 a guest's S, 4 a guest's U.  What the program may not do there, such as write mstatus, is skipped
1:
  csrw mepc, t0
  li t0, AREA
  li t1, 4
  sd t1, 8(t0)
  li t1, -1
  csrw pmpaddr0, t1
  li t1, 0x1f
  csrw pmpcfg0, t1
  li t1, 0x1800
  csrc mstatus, t1
  li t1, 0x6e80                       // FS, VS, MPIE, and MPP for S
  li t4, 0xcf                         // the flags of a page: all rights
  andi t3, t2, 1
  bnez t3, 2f
  li t1, 0x6680                       // MPP for U
  li t4, 0xdf                         // and the right of user mode
2:
  csrs mstatus, t1
  li t0, PT0
  li t1, 0x20000000                   // the start of memory as a page table has it
  or t1, t1, t4
  li t5, 512
4:
  sd t1, 0(t0)
  addi t1, t1, 0x400
  addi t0, t0, 8
  addi t5, t5, -1
  bnez t5, 4b
  li t0, PT1
  li t1, (PT0 >> 2) | 1
  sd t1, 0(t0)
  li t1, 0x20080000
  or t1, t1, t4
  li t5, 62
4:
  addi t0, t0, 8
  sd t1, 0(t0)
  li t6, 0x80000
  add t1, t1, t6
  addi t5, t5, -1
  bnez t5, 4b
  li t1, 0x21f800cf                   // the last 2 MiB belong to the handlers
  sd t1, 8(t0)
  li t0, PT2
  li t1, (PT1 >> 2) | 1
  sd t1, 16(t0)
  andi t1, t4, 0xd7
  sd t1, 0(t0)
  li t1, 8 << 60 | 1 << 44 | PT2 >> 12
  li t0, 3
  bgeu t2, t0, 5f
  csrw satp, t1
  sfence.vma
  mret
5:                                    // a guest: its own page tables, and those that map its memory
  csrw vsatp, t1
  li t0, GPT
  li t1, 0xd7
  sd t1, 0(t0)
  li t1, 0x200000df
  sd t1, 16(t0)
  li t1, 8 << 60 | 1 << 44 | GPT >> 12
  csrw hgatp, t1
  .word 0x62000073                    // hfence.gvma
  .word 0x22000073                    // hfence.vvma
  li t1, 0x444
  csrw hideleg, t1
  csrs mie, t1
  la t1, vsvec
  csrw vstvec, t1
  li t1, 0x6602
  csrw vsstatus, t1
  li t1, 1 << 39                      // MPV
  csrs mstatus, t1
  mret

  .balign 128
  .skip 120
  .dword m_passed
mvec:
  j m_all                             // exceptions, and everything if there is no table
  j .
  j .
  j m_soft
  j .
  j .
  j .
  mret                                // timer
  j .
  j m_sext
  j .
  j m_ext

.macro M_IN                           // t0: the area of this core; t1 is free
  csrw MTVAL2, t1
  csrr t0, mhartid
  slli t0, t0, 13
  li t1, AREA
  add t0, t0, t1
.endm
.macro M_OUT
  csrr t1, MTVAL2
  csrr t0, mtval
  mret
.endm

m_all:
  csrw mtval, t0
m_passed:
  csrr t0, mcause
  bgez t0, m_exc
  slli t0, t0, 1                      // twice the cause
  addi t0, t0, -6
  beqz t0, m_soft1
  addi t0, t0, -8
  beqz t0, m_timer1
  addi t0, t0, -4
  beqz t0, m_sext1
  j m_ext1
m_timer1:
  csrr t0, mtval
  mret
m_exc:
  M_IN
  sd t2, 40(t0)
  ld t1, 8(t0)
  csrr t2, mcause
  srl t1, t1, t2
  andi t1, t1, 1
  ld t2, 40(t0)
1:
  beqz t1, 1b
  csrr t1, mepc
  addi t1, t1, 4
  csrw mepc, t1
  M_OUT

m_sext:
  csrw mtval, t0
m_sext1:
  M_IN
  addi t0, t0, 24
  li t1, 1
  amoadd.d t1, t1, (t0)
  M_OUT

m_soft:
  csrw mtval, t0
m_soft1:
  M_IN
  sd t2, 32(t0)
  csrr t1, mhartid                    // another core may have sent it
  slli t1, t1, 2
  li t2, 0x2000000
  add t1, t1, t2
  sw zero, 0(t1)
  lw t2, 0(t1)
  csrr t1, mepc                       // a program that waits goes on, but not the handler for S if that was interrupted
  li t2, HERE
  bgeu t1, t2, 1f
  ld t1, 0(t0)
  beqz t1, 1f
  csrw mepc, t1
  sd zero, 0(t0)
1:
  csrsi hvip, 4                       // and one for the guest, if there is one
  ld t2, 32(t0)
  M_OUT

m_ext:
  csrw mtval, t0
m_ext1:
  M_IN
  .irp n, 1, 2, 3, 4, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
  sd x\n, 0x100+8*\n(t0)
  .endr
  csrr t1, mtval
  sd t1, 0x100+8*5(t0)
  csrr t1, MTVAL2
  sd t1, 0x100+8*6(t0)
  mv s0, t0
  csrr s1, mepc
  csrr s2, mstatus
  li t1, HERE
  bgeu s1, t1, 1f
  ld t1, 0(s0)
  beqz t1, 1f
  mv s1, t1
  sd zero, 0(s0)
1:
  ld s3, 16(s0)                       // how often this handler has run
  addi s3, s3, 1
  sd s3, 16(s0)
  li s8, 0x5a5a5a5a5a5a5a5a
  li t1, 0x6000
  and t1, t1, s2
  beqz t1, 1f                         // floating point is off
  csrr s9, fcsr
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
  fsd f\n, 0x200+8*\n(s0)
  fmv.d.x f\n, s8
  .endr
  li t1, 0x5f
  csrw fcsr, t1
1:
  li t1, 0x600
  and t1, t1, s2
  beqz t1, 1f                         // vectors are off
  csrr s4, vstart
  csrr s5, vl
  csrr s6, vtype
  csrr s7, vcsr
  csrw vstart, zero
  addi t1, s0, 0x400
  vs8r.v v0, (t1)
  addi t1, t1, 128
  vs8r.v v8, (t1)
  addi t1, t1, 128
  vs8r.v v16, (t1)
  addi t1, t1, 128
  vs8r.v v24, (t1)
  vsetvli t1, zero, e64, m8, ta, ma
  vmv.v.x v0, s8
  vadd.vx v8, v0, s3
  vmv.v.v v16, v8
  vmv.v.x v24, s3
1:
  .irp n, 1, 2, 3, 4, 10, 11, 12, 13, 14, 15, 16, 17, 26, 27, 28, 29, 30, 31
  mv x\n, s8
  .endr
  li t1, 0x800                        // the others may interrupt this one
  csrc mie, t1
  csrsi mstatus, 8
  addi t0, s0, 0x600
  andi t1, s3, 7
  beqz t1, 10f
  addi t1, t1, -1
  beqz t1, 11f
  addi t1, t1, -1
  beqz t1, 12f
  addi t1, t1, -1
  beqz t1, 13f
  addi t1, t1, -1
  beqz t1, 14f
  addi t1, t1, -1
  beqz t1, 15f
  addi t1, t1, -1
  beqz t1, 16f
  li t0, 0x200bff8                    // devices: the time, and the interrupt controller
  ld t2, 0(t0)
  li t0, 0xc001000
  lw t2, 0(t0)
  li t0, 0xc000070
  sw s3, 0(t0)
  j 20f
10:
  lr.d t2, (t0)                       // takes the program's reservation away
  j 20f
11:
  lr.d t2, (t0)
  addi t2, t2, 1
  sc.d t2, t2, (t0)
  j 20f
12:
  fence.i
  j 20f
13:
  sfence.vma
  .word 0x22000073                    // hfence.vvma
  .word 0x62000073                    // hfence.gvma
  j 20f
14:
  sd s3, 8(t0)
  .insn i 0x0f, 2, x0, t0, 2          // cbo.flush
  .insn i 0x0f, 2, x0, t0, 4          // cbo.zero
  j 20f
15:
  li t1, 0x1000                       // half the lines of a page
  add t0, s0, t1
  addi t1, t0, 2047
1:
  ld t2, 0(t0)
  addi t0, t0, 64
  bltu t0, t1, 1b
  j 20f
16:
  div t2, s8, s3
  remu t2, s8, t2
  divw t2, s3, t2
20:
  csrci mstatus, 8
  li t1, 0x800
  csrs mie, t1
  li t1, 0x600
  and t1, t1, s2
  beqz t1, 1f
  addi t1, s0, 0x400
  vl8re8.v v0, (t1)
  addi t1, t1, 128
  vl8re8.v v8, (t1)
  addi t1, t1, 128
  vl8re8.v v16, (t1)
  addi t1, t1, 128
  vl8re8.v v24, (t1)
  vsetvl zero, s5, s6
  csrw vcsr, s7
  csrw vstart, s4
1:
  li t1, 0x6000
  and t1, t1, s2
  beqz t1, 1f
  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
  fld f\n, 0x200+8*\n(s0)
  .endr
  csrw fcsr, s9
1:
  csrw mepc, s1
  csrw mstatus, s2                    // the state of the registers was not changed either
  .irp n, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
  ld x\n, 0x100+8*\n(s0)
  .endr
  ld s0, 0x100+8*8(s0)
  mret

  .balign 128
svec:
  j s_all
  .rept 8
  j .
  .endr
  j s_ext
s_all:
  csrw stval, t0
  csrr t0, scause
  bltz t0, s_ext1
  csrw HTVAL, t1
  li t0, AREA
  sd t2, 48(t0)
  ld t1, 8(t0)
  csrr t2, scause
  srl t1, t1, t2
  andi t1, t1, 1
  ld t2, 48(t0)
1:
  beqz t1, 1b
  csrr t1, sepc
  addi t1, t1, 4
  csrw sepc, t1
  j 2f
s_ext:
  csrw stval, t0
s_ext1:
  csrw HTVAL, t1
  li t0, AREA
  ld t1, 0(t0)
  beqz t1, 2f
  csrw sepc, t1
  sd zero, 0(t0)
2:
  csrr t1, HTVAL
  csrr t0, stval
  sret

  .balign 4
vsvec:                                // a guest's own: only the software interrupt that m_soft gives it
  csrci sip, 2
  sret
