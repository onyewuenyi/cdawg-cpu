#!/usr/bin/env python3
"""Random vector programs.  usage: vrand.py SEED [N] > prog.S
Each random instruction word (legal or not) is followed by a dump of the registers it can change, so that the
signature can be compared with the one Sail produces.  Traps are recorded and skipped.  PMP makes the code read-only,
so that a wild store cannot change it, and closes a page in the middle of the data.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import random, sys
seed = int(sys.argv[1]); N = int(sys.argv[2]) if len(sys.argv) > 2 else 150
R = random.Random(seed); o = []; p = o.append
EDGE = [0, 1, 2, 3, 7, 8, 15, 16, 31, 63, 127, 128, 255, 0x7fff, 0x8000, 0xffff, 0x7fffffff, 0x80000000, 0xffffffff, 2**63 - 1, 2**63, 2**64 - 1, 2**64 - 2]
def val(): return R.choice(EDGE) if R.random() < .5 else R.getrandbits(R.choice([4, 8, 16, 32, 64]))
def dw(n):
    for _ in range(n): p(f" .dword {sum((R.choice([0, 0xff, 0x80, 0x7f, 1]) if R.random() < .4 else R.getrandbits(8)) << 8 * k for k in range(8)):#x}")
p(""".globl _start
_start: la t0, trap; csrw mtvec, t0; li t0, 0x6600; csrs mstatus, t0
 la s0, begin_signature; la s1, buf
 la t0, hole; srli t0, t0, 2; ori t0, t0, 0x1ff; csrw pmpaddr0, t0
 la t0, _start; srli t0, t0, 2; csrw pmpaddr1, t0; la t0, init; srli t0, t0, 2; csrw pmpaddr2, t0
 li t0, 0x8d0098; csrw pmpcfg0, t0
 vsetvli t0, zero, e8, m8, tu, mu; la t0, init; vl8re8.v v0, (t0); addi t0, t0, 128; vl8re8.v v8, (t0)
 addi t0, t0, 128; vl8re8.v v16, (t0); addi t0, t0, 128; vl8re8.v v24, (t0)""")
OPI = [0, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 14, 15, 16, 17, 18, 19, 23] + list(range(24, 40)) + list(range(40, 50))
OPM = list(range(0, 12)) + [14, 15, 16, 18, 20, 23] + list(range(24, 64))
for k in range(N):
    if k % 3 == 0:                                                       # new vector type, mostly legal
        sew = R.randrange(4); lm = R.choice([0, 0, 1, 2, 3, 5, 6, 7])
        vt = lm | sew << 3 | R.choice([0, 0, 0x40, 0x80, 0xc0])
        if R.random() < .03: vt = R.getrandbits(9)
        p(f" li t1, {R.choice([R.randrange(0, 20), 200, 1000])}; li t2, {vt}; vsetvl t0, t1, t2; sd t0, 0(s0); addi s0, s0, 8")
        if vt & 4 and (8 << sew) > 64 >> (8 - lm): sew, lm = 0, 0
        g = 1 << (lm if lm < 4 else 0)
    if R.random() < .1: p(f" csrwi vxrm, {R.randrange(4)}")
    al = R.random() < .85
    r = lambda m=1: R.randrange(32) // (g * m if al and g * m <= 8 else 1) * (g * m if al and g * m <= 8 else 1)
    vm = R.random() < .6; f3 = R.choice([0, 2, 3, 4, 6]); kind = R.random(); base = "s1"
    p(f" li a1, {val():#x}; li a2, {val():#x}")
    vd, vs2, vs1 = r(), r(), r()
    if not vm and al and vd == 0: vd = 8
    if kind < .66:                                                       # arithmetic
        f6 = R.choice(OPM if f3 in (2, 6) else OPI)
        if f3 in (4, 6): vs1 = R.choice([11, 12])
        elif f3 == 3: vs1 = R.randrange(32)
        elif f3 == 2 and f6 == 16: vs1 = R.choice([0, 16, 17])
        elif f3 == 2 and f6 == 18: vs1 = R.randrange(2, 8)
        elif f3 == 2 and f6 == 20: vs1 = R.choice([1, 2, 3, 16, 17]); vs2 = 0 if vs1 == 17 else vs2
        if f3 in (2, 6) and f6 in (16, 23) or (f3 in (0, 3, 4) and f6 == 23 and vm): vm = f6 != 16 or vs1 == 0 or f3 == 6 or vm; vs2 = 0 if f3 != 2 and R.random() < .9 else vs2
        if f3 in (2, 6) and f6 >= 48 and al: vd = r(2)
        w = f6 << 26 | vm << 25 | vs2 << 20 | vs1 << 15 | f3 << 12 | vd << 7 | 0x57
        if f3 == 2 and f6 == 16: w = w & ~(31 << 7) | 10 << 7
    else:                                                                # memory
        ew = R.randrange(4); st = R.random() < .45; mop = R.choice([0, 0, 1, 2, 3]); nf = R.choice([0, 0, 0, 1, 2, 3, 7])
        lum = 0
        if mop == 0:
            lum = R.choice([0, 0, 0, 8, 11, 16]) if not st else R.choice([0, 0, 8, 11])
            if lum in (8, 11): vm = 1
            if lum == 11: ew = nf = 0
            if lum == 8: nf = R.choice([0, 1, 3, 7]); vd = vd // (nf + 1) * (nf + 1); ew = 0 if st else ew
        elif mop == 2:
            p(f" li a2, {R.choice([0, 1, 2, 4, 8, 16, 24, -1, -8, 3, 40, val() if R.random() < .2 else 5])}"); lum = 12
        else:
            lum = vs2
            if R.random() < .9:                                          # keep the indices inside the buffer
                m = [0xffffffffffffffff, 0x01ff01ff01ff01ff, 0x1ff000001ff, 0x1ff][ew]
                p(f" csrr t1, vl; csrr t2, vtype; vsetvli t0, zero, e64, m8, tu, mu; li t0, {m:#x}; vand.vx v{vs2 & 24}, v{vs2 & 24}, t0; vsetvl zero, t1, t2")
        off = R.choice([0, 0, 0, 8, 16, R.randrange(64)])
        if R.random() < .12: off = 4096 - 2048 + 2048 - R.randrange(1, 40)                # runs into the forbidden page
        p(f" li a1, {off}; add a1, a1, s1")
        w = nf << 29 | mop << 26 | vm << 25 | lum << 20 | 11 << 15 | [0, 5, 6, 7][ew] << 12 | vd << 7 | (0x27 if st else 0x07)
    if R.random() < .02: w ^= 1 << R.randrange(7, 32)
    if R.random() < .03: p(f" csrwi vstart, {R.randrange(1, 9)}")
    p(f" li a0, {0xfeed0000 + k:#x}; csrw mscratch, s0\n .word {w:#010x}\n csrr s0, mscratch; la s1, buf; csrr t0, vstart; csrr t1, vl; csrr t2, vtype; csrr t3, vcsr; csrw vstart, zero")
    p(" sd t0, 0(s0); sd t1, 8(s0); sd t2, 16(s0); sd t3, 24(s0); sd a0, 32(s0); csrr t0, mstatus; sd t0, 40(s0); addi s0, s0, 48")
    for q in sorted({0, vd & 24}): p(f" vs8r.v v{q}, (s0); addi s0, s0, 128")
p(""" ld t0, 0(s1)
 li t1, 520; mv t2, s1
1: ld t0, 0(t2); sd t0, 0(s0); addi t2, t2, 8; addi s0, s0, 8; addi t1, t1, -1; bnez t1, 2f
 la t0, tohost; li t1, 1; sd t1, 0(t0)
3: j 3b
2: la t0, hole; bltu t2, t0, 1b; la t0, hole2; bgeu t2, t0, 1b; mv t2, t0; j 1b
.align 2
trap: csrr s0, mscratch; csrr t4, mcause; csrr t5, mepc; csrr t6, mtval; sd t4, 0(s0); sd t5, 8(s0); sd t6, 16(s0); addi s0, s0, 24; csrw mscratch, s0
 addi t5, t5, 4; csrw mepc, t5; mret
.align 8
init:""")
dw(64)
p(".align 12\nbuf:"); dw(512)
p("hole: .zero 4096\nhole2:"); dw(16)
p(".align 6\n.globl tohost\ntohost: .dword 0\n.align 6\n.globl begin_signature\nbegin_signature:")
p(f" .zero {N * 400 + 8192}\n.globl end_signature\nend_signature:")
print("\n".join(o))
