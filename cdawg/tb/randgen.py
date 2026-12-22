#!/usr/bin/env python3
"""Generate a random self-terminating program that stresses out-of-order execution.

Aliasing loads/stores of mixed sizes in a tiny region (plus far lines that conflict in the L1),
unpredictable forward branches, nested loops, calls, atomics, divides and long dependence chains.
Correctness is judged by the harness's lock-step model.   usage: randgen.py SEED > out.S
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import random, sys
R = random.Random(int(sys.argv[1]))
regs = [f"x{i}" for i in range(8, 32) if i not in (26, 27)]     # x26: data base, x27: loop counter
rr = lambda: R.choice(regs + ["x0"])
rd = lambda: R.choice(regs)
RRR = """add sub and or xor sll srl sra slt sltu addw subw sllw srlw sraw mul mulh mulhu mulhsu mulw sh1add sh2add
 sh3add add.uw sh1add.uw andn orn xnor min max minu maxu rol ror rolw rorw bset bclr binv bext clmul clmulh czero.eqz czero.nez""".split()
DIV = "div divu rem remu divw divuw remw remuw".split()
RR1 = "clz ctz cpop clzw ctzw cpopw sext.b sext.h zext.h orc.b rev8".split()
out, lab = [], 0
def e(s): out.append("  " + s)
def mem():
    sz = R.choice("bhwd"); n = dict(b=1, h=2, w=4, d=8)[sz]
    off = R.randrange(0, 64) if R.random() < .7 else R.choice([-2048, -1024, 1024, 1984]) + R.randrange(0, 56)
    if R.random() < .85: off -= off % n                              # the rest are misaligned
    base = "x26"
    if R.random() < .35:                                             # address known only late
        t = rd(); e(f"andi {t}, {rd()}, 56"); e(f"add {t}, {t}, x26"); base = t; off = R.choice([0, 8, 16, 1024])
    if R.random() < .5: e(f"s{sz} {rr()}, {off}({base})")
    else: e(f"l{sz}{R.choice(['', 'u']) if sz != 'd' else ''} {rd()}, {off}({base})")
def op(depth):
    global lab
    p = R.random()
    if p < .38: e(f"{R.choice(RRR)} {rd()}, {rr()}, {rr()}")
    elif p < .46: e(f"addi {rd()}, {rr()}, {R.randrange(-2048, 2048)}")
    elif p < .50: e(f"{R.choice(RR1)} {rd()}, {rr()}")
    elif p < .52: e(f"{R.choice(DIV)} {rd()}, {rr()}, {rr()}")
    elif p < .82: mem()
    elif p < .94:
        lab += 1; l = lab
        t = rr()
        if R.random() < .5: t = rd(); e(f"andi {t}, {rr()}, {R.choice([1, 3, 7])}")
        e(f"{R.choice(['beq', 'bne', 'blt', 'bge', 'bltu', 'bgeu'])} {t}, {rr()}, f{l}")
        for _ in range(R.randrange(1, 7)): op(depth + 1) if depth < 3 else e(f"xor {rd()}, {rr()}, {rr()}")
        out.append(f"f{l}:")
    elif p < .96: e(f"call fn{R.randrange(4)}")
    elif p < .98:
        t = rd(); s = R.choice("wd"); e(f"addi {t}, x26, {R.randrange(0, 8) * 8}")
        if R.random() < .7: e(f"amo{R.choice(['add', 'swap', 'xor', 'and', 'or', 'min', 'maxu'])}.{s} {rd()}, {rr()}, ({t})")
        else: e(f"lr.{s} {R.choice([r for r in regs if r != t])}, ({t})"); e(f"sc.{s} {rd()}, {rr()}, ({t})")
    elif p < .99: e("fence")
    else: e(f"csrrw {rd()}, mscratch, {rr()}")
print(""".option norelax
.globl _start
.section .text
_start:
  la x26, data
  la sp, stack""")
for i, r in enumerate(regs): e(f"li {r}, {R.choice([R.getrandbits(64), R.getrandbits(12), R.getrandbits(32), i])}")
for i in range(R.randrange(3, 7)):
    e(f"li x27, {R.randrange(5, 40)}"); out.append(f"L{i}:")
    for _ in range(R.randrange(20, 120)): op(0)
    e("addi x27, x27, -1"); e(f"beqz x27, E{i}"); e(f"j L{i}"); out.append(f"E{i}:")
e("la x5, tohost"); e("li x6, 1"); e("sd x6, 0(x5)"); out.append("1: j 1b")
for i in range(4):
    out.append(f"fn{i}:")
    if i: e("addi sp, sp, -16"); e("sd ra, 8(sp)")
    for _ in range(R.randrange(2, 8)): e(f"{R.choice(RRR)} {rd()}, {rr()}, {rr()}")
    if i: mem(); e(f"call fn{i-1}"); e("ld ra, 8(sp)"); e("addi sp, sp, 16")
    e("ret")
print("\n".join(out))
print(""".data
.balign 64
.globl tohost
tohost: .dword 0
.balign 4096
.space 2048
data:""")
for _ in range(1024): print(f"  .dword {R.getrandbits(64)}")
print(".space 4096\nstack:")
