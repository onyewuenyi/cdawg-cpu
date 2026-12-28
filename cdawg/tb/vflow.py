#!/usr/bin/env python3
"""Dense random vector code.  usage: vflow.py SEED [BLOCKS] > prog.S
vrand.py looks at one instruction at a time; this one runs them back to back, with dependences, loops, branches that
mispredict, stores that overlap later loads, and accesses that cross lines and run into a forbidden page.  Traps are skipped.
Registers are dumped after each block.  With TU=1 every vector type is tail- and mask-undisturbed.  IRQ=1 is for run_irq.sh.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import os, random, sys
from irqpass import BEFORE, FIRST, TRAP
R = random.Random(int(sys.argv[1])); NB = int(sys.argv[2]) if len(sys.argv) > 2 else 14; TU = os.environ.get("TU") == "1"; p = print
p(""".globl _start
_start:""" + FIRST + """ la t0, trap; csrw mtvec, t0; li t0, 0x6600; csrs mstatus, t0
 la s0, sig; la s1, buf
 la t0, hole; srli t0, t0, 2; ori t0, t0, 0x1ff; csrw pmpaddr0, t0
 la t0, _start; srli t0, t0, 2; csrw pmpaddr1, t0; la t0, init; srli t0, t0, 2; csrw pmpaddr2, t0
 li t0, 0x8d0098; csrw pmpcfg0, t0
 vsetvli t0, zero, e8, m8, tu, mu; la t0, init; vl8re8.v v0, (t0); addi t0, t0, 128; vl8re8.v v8, (t0)
 addi t0, t0, 128; vl8re8.v v16, (t0); addi t0, t0, 128; vl8re8.v v24, (t0)
 li s4, 0x9e3779b97f4a7c15; li s5, 12345""")
FI = "vadd vsub vminu vmin vmaxu vmax vand vor vxor vsll vsrl vsra vandn vrol vror".split()
FM = "vmul vmulh vmulhu vmulhsu".split(); FA = "vmacc vnmsac vmadd vnmsub".split()
FF = "vfadd vfsub vfmul vfmin vfmax vfsgnj vfsgnjn vfsgnjx".split(); FMA = "vfmacc vfnmacc vfmsac vfnmsac vfmadd vfnmadd vfmsub vfnmsub".split()
SER = ["vdivu.vv", "vsaddu.vv", "vssrl.vv", "vaadd.vv"]; lab = 0
class T: pass
t = T(); t.e = 0; t.m = 0
def vset():
    global t
    t.e = R.randrange(4); t.m = R.choice([0, 0, 0, 1, 2, 3, -1, -2])
    if t.m < 0 and t.e > 3 + t.m: t.m = 0
    ag = "tu, mu" if TU else R.choice(["ta, ma", "ta, ma", "tu, mu", "ta, mu", "tu, ma"]); ty = f"e{8 << t.e}, {'m' if t.m >= 0 else 'mf'}{1 << abs(t.m)}, {ag}"; k = R.random()
    if k < .25: p(f" vsetvli t0, zero, {ty}")
    elif k < .6: p(f" vsetivli {R.choice(['zero', 't0'])}, {R.randrange(32)}, {ty}")
    elif k < .95: p(f" andi t1, s5, {R.choice([15, 31, 127])}; vsetvli {R.choice(['zero', 't0', 'a4'])}, t1, {ty}")
    else: p(f" csrr t1, vtype; csrr t2, vl; vsetvl t0, t2, t1; vsetvli t0, zero, {ty}")
def g(m=None):
    n = 1 << max(0, t.m if m is None else m); return R.randrange(1 if n < 8 else 0, 32 // n) * n
def dst(m=None):
    r = g(m); return r if r else 8
def moves():                                                             # whole registers, which rename gives a second name
    for _ in range(R.choice([1, 1, 2, 4])):
        n = R.choice([1, 1, 2, 4, 8]); a, d = R.randrange(32 // n) * n, R.randrange(32 // n) * n; p(f" vmv{n}r.v v{d}, v{a}")
        if R.random() < .4: p(f" vadd.vi v{R.choice([a, d]) // (1 << max(0, t.m)) * (1 << max(0, t.m)) or 8}, v{dst()}, {R.randrange(-16, 16)}")
def chain():                                                             # integer sums that add to the one before
    d, w = dst(), dst(t.m + 1) if t.e < 3 and t.m < 3 else 0
    for _ in range(R.randrange(2, 6)):
        mk = R.choice(["", "", ", v0.t"]); a, b = dst(), dst(); q = R.random()
        if w and q < .4:
            while w <= a < w + (2 << max(0, t.m)): a = dst()
            while w <= b < w + (2 << max(0, t.m)): b = dst()
            p(f" {R.choice(['vwmaccu.vv', 'vwmacc.vv', 'vwmaccsu.vv'])} v{w}, v{a}, v{b}{mk}")
        elif q < .85: p(f" {R.choice(FA[:2] * 3 + FA[2:])}.vv v{d}, v{a}, v{b}{mk}")
        else: p(f" vadd.vv v{d}, v{d}, v{b}{mk}")
def one():
    global lab
    k = R.random()
    if k < .10: return moves()
    if k < .15: return chain()
    k = R.random(); mk = R.choice(["", "", ", v0.t"]); d, a, b = dst(), dst(), dst()
    if k < .2: p(f" {R.choice(FI)}.vv v{d}, v{a}, v{b}{mk}") if R.random() < .6 else p(f" {R.choice(FI)}.vx v{d}, v{a}, {R.choice(['s4', 's5', 'a4'])}{mk}")
    elif k < .27: p(f" {R.choice(FM)}.vv v{d}, v{a}, v{b}{mk}") if R.random() < .5 else p(f" {R.choice(FA)}.vv v{d}, v{a}, v{b}{mk}")
    elif k < .33: p(f" {R.choice(['vmseq', 'vmsltu', 'vmsle', 'vmsne'])}.vv v0, v{a}, v{b}{mk}")
    elif k < .36: p(f" {R.choice(['vmand', 'vmxor', 'vmnor', 'vmorn'])}.mm v{R.choice([0, 0, d])}, v{a}, v{b}")
    elif k < .40: p(f" vmerge.vvm v{d}, v{a}, v{b}, v0") if R.random() < .5 else p(f" {R.choice(['vmv.v.i v%d, %d' % (d, R.randrange(-16, 16)), 'vmv.v.x v%d, s5' % d, 'vid.v v%d%s' % (d, mk), 'vmv.s.x v%d, s4' % d])}")
    elif k < .46 and t.e >= 1:
        q = R.random()
        if q < .25 and t.e < 3 and t.m < 3:                              # widening, and narrowing again
            w = dst(t.m + 1); a = b = 0
            while a == 0 or (w <= a < w + (2 << max(0, t.m))): a = g()
            while b == 0 or (w <= b < w + (2 << max(0, t.m))): b = g()
            p(f" {R.choice(['vfwadd.vv', 'vfwsub.vv', 'vfwmul.vv', 'vfwmacc.vv', 'vfwnmacc.vv', 'vfwmsac.vv', 'vfwnmsac.vv'])} v{w}, v{a}, v{b}{mk}") if R.random() < .6 else p(f" {R.choice(['vfwcvt.f.f.v', 'vfwcvt.x.f.v', 'vfwcvt.rtz.xu.f.v', 'vfwcvt.f.x.v', 'vfwcvt.f.xu.v'])} v{w}, v{a}{mk}")
            if R.random() < .5: p(f" {R.choice(['vfncvt.f.f.w', 'vfncvt.rod.f.f.w', 'vfncvt.x.f.w', 'vfncvt.rtz.xu.f.w', 'vfncvt.f.x.w', 'vfncvt.f.xu.w'])} v{a}, v{w}")
        elif q < .35: p(f" {R.choice(['vfcvt.x.f.v', 'vfcvt.xu.f.v', 'vfcvt.rtz.x.f.v', 'vfcvt.f.x.v', 'vfcvt.f.xu.v', 'vfclass.v'])} v{d}, v{a}{mk}")
        elif q < .5:
            r = R.randrange(1 if R.random() < .7 else 0, 32) if R.random() < .8 else 0
            p(f" {R.choice(['vfredusum', 'vfredosum', 'vfredmin', 'vfredmax'] + ['vfwredusum', 'vfwredosum'] * (t.e < 3))}.vs v{r}, v{a}, v{R.randrange(1, 32)}{mk}")
        elif q < .75: p(f" {R.choice(FF)}.vv v{d}, v{a}, v{b}{mk}")
        else: p(f" {R.choice(FMA)}.vv v{d}, v{a}, v{b}{mk}")
        if R.random() < .15: p(f" frflags t1; add s5, s5, t1")
    elif k < .5 and t.e < 3 and t.m < 3:
        w = dst(t.m + 1); a = b = 0
        while a == 0 or (w <= a < w + (2 << max(0, t.m))): a = g()
        while b == 0 or (w <= b < w + (2 << max(0, t.m))): b = g()
        p(f" {R.choice(['vwaddu.vv', 'vwadd.vv', 'vwsub.vv', 'vwmul.vv', 'vwmaccu.vv', 'vwmacc.vv', 'vwmaccsu.vv'])} v{w}, v{a}, v{b}{mk}")
        if R.random() < .5: p(f" vnsrl.wi v{a}, v{w}, {R.randrange(16)}")
    elif k < .53 and t.m <= 0 and d != a and d != b: p(f" {R.choice(['vrgather.vv v%d, v%d, v%d' % (d, a, b), 'vslideup.vi v%d, v%d, %d' % (d, a, R.randrange(9)), 'vslidedown.vi v%d, v%d, %d' % (d, a, R.randrange(9)), 'vslide1down.vx v%d, v%d, s5' % (d, a), 'vslide1up.vx v%d, v%d, s5' % (d, a)])}{mk}")
    elif k < .57: p(f" {R.choice(['vredsum', 'vredmaxu', 'vredmin', 'vredxor'])}.vs v{R.choice([0, R.randrange(1, 32)])}, v{a}, v{R.randrange(1, 32)}{mk}")
    elif k < .62: p(f" {R.choice(['vmv.x.s a4, v%d' % a, 'vcpop.m a4, v%d%s' % (a, mk), 'vfirst.m a4, v%d%s' % (a, mk)])}; add s5, s5, a4")
    elif k < .65: p(f" {R.choice(SER)} v{d}, v{a}, v{b}{mk}")
    elif k < .87:                                                        # memory
        ew = R.choice([t.e, t.e, R.randrange(4)]); em = ew - t.e + t.m
        if not -3 <= em <= 3 or (em < 0 and ew > 3 + em): return
        o = R.choice([R.randrange(256), R.randrange(32) * 16, R.randrange(300, 2000), 4096 - R.randrange(1, 200) if R.random() < .3 else 64])
        r = g(em) or 8; q = R.random(); p(f" li t2, {o}; add a1, s1, t2")
        if q < .3: p(f" v{R.choice(['l', 's'])}e{8 << ew}.v v{r}, (a1){mk}")
        elif q < .55: p(f" vse{8 << ew}.v v{r}, (a1){mk}; vle{8 << ew}.v v{g(em) or 8}, ({R.choice(['a1', 'a1', 's1'])})")
        elif q < .7: p(f" sd s4, {R.randrange(-8, 40)}(a1); vle{8 << ew}.v v{r}, (a1); sb s5, 3(a1)")
        elif q < .8: p(f" vse{8 << ew}.v v{r}, (a1); ld a4, {R.randrange(-8, 40)}(a1); add s5, s5, a4")
        elif q < .9: n = R.choice([1, 2, 4]); r = R.randrange(1, 32 // n) * n; p(f" vs{n}r.v v{r}, (a1); vl{n}re8.v v{R.randrange(1, 32 // n) * n}, (a1)")
        else: p(f" li t2, {R.choice([8, 16, -8, 3])}; {R.choice(['vlse', 'vsse'])}{8 << ew}.v v{r}, (a1), t2{mk}")
    elif k < .95:                                                        # a branch that depends on data
        lab += 1; me = lab; p(f" slli t1, s4, 13; xor s4, s4, t1; srli t1, s4, 7; xor s4, s4, t1; slli t1, s4, 17; xor s4, s4, t1; andi t1, s4, 1; beqz t1, {me}f")
        for _ in range(R.randrange(1, 4)): one()
        if R.random() < .4:
            vset(); one()
        p(f"{me}:"); vset()
    elif k < .96: p(f" csrwi vxrm, {R.randrange(4)}")
    elif k < .97: p(" fsflagsi 0")
    else: vset()
for b in range(NB):
    vset(); lab += 1; top = lab
    p(f" li s6, {R.randrange(1, 7)}\n{top}:"); vset()
    for _ in range(R.randrange(4, 14)): one()
    p(f" addi s6, s6, -1; blez s6, 9999f; j {top}b\n9999:")
    p(" csrr t0, vl; csrr t1, vtype; csrr t2, fcsr; sd t0, 0(s0); sd t1, 8(s0); sd t2, 16(s0); sd s5, 24(s0); addi s0, s0, 32")
    for q in (0, 8, 16, 24): p(f" vs8r.v v{q}, (s0); addi s0, s0, 128")
p(""" vsetvli t0, zero, e8, m8, tu, mu; li t1, 32; mv t2, s1
1: vle8.v v0, (t2); vse8.v v0, (s0); addi t2, t2, 128; addi s0, s0, 128; addi t1, t1, -1; bnez t1, 1b
 la t0, tohost; li t1, 1; sd t1, 0(t0)
3: j 3b
.align 2
trap:""" + TRAP + """ csrr t4, mepc; csrr t5, mcause; csrr t6, mtval; add s5, s5, t5; csrw vstart, zero; addi t4, t4, 4; csrw mepc, t4; mret
.align 8
init:""")
for n, name in ((64, None), (512, "buf")):
    if name: p(f".align 12\n{name}:")
    for _ in range(n): p(f" .dword {R.choice([R.getrandbits(64), R.getrandbits(8), sum(R.randrange(0x3f000000, 0x41000000) << s for s in (0, 32)), 0x3ff0000000000000 + R.getrandbits(53)]):#x}")
p(f"hole: .zero 4096\n.align 6\n.globl tohost\ntohost: .dword 0\n{BEFORE}.align 6\n.globl begin_signature\nbegin_signature:\nsig: .zero {NB * 544 + 4096}\n.globl end_signature\nend_signature:")
