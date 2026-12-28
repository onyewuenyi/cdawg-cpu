#!/usr/bin/env python3
"""Generate a random self-terminating program that stresses out-of-order execution.

Aliasing loads/stores of mixed sizes in a tiny region (plus far lines that conflict in the L1),
unpredictable forward branches, nested loops, calls, atomics, divides and long dependence chains.
Correctness is judged by the harness's lock-step model.   usage: [IRQ=1] randgen.py SEED > out.S
IRQ=1 is for run_irq.sh, which interrupts the program: it then also uses devices, switches interrupts off and on, takes exceptions and
waits in loops that only an interrupt ends.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import os, random, sys
R = random.Random(int(sys.argv[1]))
regs = [f"x{i}" for i in range(8, 32) if i not in (26, 27)]     # x26: data base, x27: loop counter
rr = lambda: R.choice(regs + ["x0"])
rd = lambda: R.choice(regs)
RRR = """add sub and or xor sll srl sra slt sltu addw subw sllw srlw sraw mul mulh mulhu mulhsu mulw sh1add sh2add
 sh3add add.uw sh1add.uw andn orn xnor min max minu maxu rol ror rolw rorw bset bclr binv bext clmul clmulh czero.eqz czero.nez""".split()
DIV = "div divu rem remu divw divuw remw remuw".split()
RR1 = "clz ctz cpop clzw ctzw cpopw sext.b sext.h zext.h orc.b rev8".split()
out, lab = [], 0
fr = lambda: f"f{R.randrange(32)}"
fmt = lambda: R.choice("ssdddh")
RM = ["", "", "", ", rne", ", rtz", ", rdn", ", rup", ", rmm"]
SPECIAL = [0, 1 << 63, 0x3ff0000000000000, 0x7ff0000000000000, 0xfff0000000000000, 0x7ff8000000000000, 0x7ff0000000000001, 1, 0xfffffffffffff,
  0x10000000000000, 0x7fefffffffffffff, 0x3ca0000000000000, 0x41dfffffffc00000, 0x43e0000000000000, 0xffffffff00000000, 0xffffffff80000000,
  0xffffffff3f800000, 0xffffffff7f800000, 0xffffffff7fc00000, 0xffffffff7f800001, 0xffffffff00000001, 0xffffffff007fffff, 0xffffffff7f7fffff,
  0xffffffffffff0000, 0xffffffffffff3c00, 0xffffffffffff7c00, 0xffffffffffff7e00, 0xffffffffffff7c01, 0xffffffffffff0001, 0xffffffffffff7bff]
def fpval():                                                         # special values, near-equal exponents, or noise
    p = R.random()
    if p < .35: return R.choice(SPECIAL)
    if p < .55: return R.getrandbits(1) << 63 | R.randrange(1000, 1060) << 52 | R.getrandbits(52)
    if p < .75: return 0xffffffff << 32 | R.getrandbits(1) << 31 | R.randrange(110, 145) << 23 | R.getrandbits(23)
    if p < .90: return 0xffffffffffff << 16 | R.getrandbits(16)
    return R.getrandbits(64)
def fpop():
    p, t, m = R.random(), fmt(), R.choice(RM)
    if p < .30: e(f"{R.choice(['fadd', 'fsub', 'fmul'])}.{t} {fr()}, {fr()}, {fr()}{m}")
    elif p < .48: e(f"{R.choice(['fmadd', 'fmsub', 'fnmadd', 'fnmsub'])}.{t} {fr()}, {fr()}, {fr()}, {fr()}{m}")
    elif p < .53: e(f"fdiv.{t} {fr()}, {fr()}, {fr()}{m}") if R.random() < .6 else e(f"fsqrt.{t} {fr()}, {fr()}{m}")
    elif p < .60: e(f"{R.choice(['fmin', 'fmax', 'fminm', 'fmaxm', 'fsgnj', 'fsgnjn', 'fsgnjx'])}.{t} {fr()}, {fr()}, {fr()}")
    elif p < .66: e(f"{R.choice(['feq', 'flt', 'fle', 'fltq', 'fleq'])}.{t} {rd()}, {fr()}, {fr()}")
    elif p < .70: e(f"fcvt.{R.choice(['w', 'wu', 'l', 'lu'])}.{t} {rd()}, {fr()}{m}")
    elif p < .74: k = R.choice(['w', 'wu', 'l', 'lu']); e(f"fcvt.{t}.{k} {fr()}, {rr()}{'' if t == 'd' and k[0] == 'w' else m}")
    elif p < .78: a, b = R.sample("sdh", 2); e(f"fcvt.{a}.{b} {fr()}, {fr()}{m if 'sdh'.index(a) != 1 and not (a == 's' and b == 'h') else ''}")
    elif p < .81: e(f"{R.choice(['fround', 'froundnx'])}.{t} {fr()}, {fr()}{m}")
    elif p < .83: e(f"fclass.{t} {rd()}, {fr()}")
    elif p < .84: e(f"fcvtmod.w.d {rd()}, {fr()}, rtz")
    elif p < .88: e(f"fmv.{dict(s='x.w', d='x.d', h='x.h')[t]} {rd()}, {fr()}") if R.random() < .5 else e(f"fmv.{dict(s='w.x', d='d.x', h='h.x')[t]} {fr()}, {rr()}")
    elif p < .89: e(f"fli.{t} {fr()}, {R.choice(['-1.0', 'min', '0.25', '1.5', '256', 'inf', 'nan'])}")
    elif p < .98:
        k, n = R.choice([("h", 2), ("w", 4), ("d", 8), ("d", 8)]); o = R.randrange(0, 128); o -= o % n if R.random() < .9 else 0
        b = "x26" if R.random() < .6 else "sp"
        e(f"f{R.choice('ls')}{k} {fr()}, {o - (512 if b == 'sp' else 0)}({b})")
    elif p < .99: e(R.choice([f"frflags {rd()}", f"frcsr {rd()}", f"fsflags {rd()}, {rr()}"]))
    else: e(f"csrrwi {rd()}, frm, {R.randrange(5)}")
FPW = R.choice([0, 0, .15, .4, .7])                                  # share of floating-point work in this program
MVW = R.choice([.02, .1, .3])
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
VM = R.random() < .5                                                 # run in S-mode with shuffled and aliased 4 KiB pages
def remap():                                                         # point a page somewhere else
    a, b = R.sample(regs, 2)
    e(f"la {a}, pt0"); e(f"la {b}, data-2048+{4096 * R.randrange(3)}"); e(f"srli {b}, {b}, 2"); e(f"ori {b}, {b}, 0xcf")
    v = 8 * R.randrange(3); e(f"sd {b}, {v}({a})")
    k = R.randrange(4)                                               # everything, this page, this address space, or both; pt0 belongs to space 1
    if k & 1: e(f"li {a}, {0x40000000 + 4096 * v // 8}")
    if k & 2: e(f"li {b}, 1")
    e(f"sfence.vma {a if k & 1 else 'x0'}, {b if k & 2 else 'x0'}")
def switch():                                                        # change address space, invalidating nothing
    a, b, c = R.sample(regs, 3); n = R.randrange(2)
    e(f"la {a}, {['pt2', 'pt2b'][n]}"); e(f"srli {a}, {a}, 12"); e(f"li {b}, {8 << 60 | (n + 1) << 44}"); e(f"or {a}, {a}, {b}"); e(f"csrw satp, {a}")
IRQ = os.environ.get("IRQ") == "1"; AREA = 0x87ff2000                  # what irq_handler.S has for the program
IRW = R.choice([.02, .05, .1]) if IRQ else 0; busy = False
def irqop(depth):
    global lab, busy
    p = R.random(); a, b = R.sample(regs, 2); st, sc, ie = ("sstatus", "s", 2) if VM else ("mstatus", "m", 8)
    if p < .35:                                                      # the timer, the interrupt controller and the serial port
        n, k = R.choice([(0x200bff8, "d"), (0x200bffc, "wu"), (0x2004000, "d"), (0xc001000, "w"), (0xc000000 + 4 * R.randrange(11, 32), "w"), (0x10000005, "bu")])
        e(f"li {a}, {n}"); e(f"l{k} {R.choice([a, b])}, 0({a})")
    elif p < .45: e(f"li {a}, {0xc000000 + 4 * R.randrange(11, 32)}"); e(f"sw {b}, 0({a})")
    elif p < .52: e("wfi")
    elif p < .57: e("fence.i")
    elif p < .67: e(f"csrr {a}, {R.choice([st, sc + 'epc', sc + 'cause', sc + 'tvec', sc + 'tval', sc + 'ie'])}")
    elif p < .78: e(R.choice(["ecall", "csrrw x0, 0x5c0, x0", f"ld {a}, 0(x0)", f"sd {a}, 8(x0)"]))       # each 4 bytes long
    elif p < .89 and not busy:                                       # interrupts off for a while
        busy = True; e(f"csrci {st}, {ie}")
        for _ in range(R.randrange(1, 9)): op(max(depth, 2))
        e(f"csrsi {st}, {ie}"); busy = False
    elif not busy:                                                   # the handler returns to where the first word of its area says
        busy = True; lab += 1; l = lab; e(f"li {a}, {AREA}"); e(f"la {b}, w{l}"); e(f"sd {b}, 0({a})"); out.append(f"v{l}:")
        for _ in range(R.choice([0, 1, 2, 3, 5, 9])): op(max(depth, 2))
        e(f"j v{l}"); out.append(f"w{l}:"); busy = False
def op(depth):
    global lab
    if IRQ and R.random() < IRW: return irqop(depth)
    if VM and R.random() < .004: return remap()
    if VM and R.random() < .01: return switch()
    if R.random() < FPW: return fpop()
    if R.random() < MVW:                 # register moves, some of them in bursts: rename handles these by itself
        for _ in range(R.choice([1, 1, 2, 6])):
            p = R.random(); a, b = rd(), rr()
            if p < .55: e(f"mv {a}, {b}")
            elif p < .65: e(f"mv {b}, {b}")
            elif p < .75: e(f"li {a}, 0")
            elif p < .85: e(f"add {a}, {b}, x0")
            else: b = fr(); e(f"fmv.d {fr()}, {b}")
        return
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
    else: e(f"csrrw {rd()}, {'sscratch' if VM else 'mscratch'}, {rr()}")
print(""".option norelax
.globl _start
.section .text
_start:
  la x26, data
  la sp, stack""")
for i, r in enumerate(regs): e(f"li {r}, {R.choice([R.getrandbits(64), R.getrandbits(12), R.getrandbits(32), i])}")
e("li x5, 0x2000"); e("csrs mstatus, x5")
if IRQ: e(f"li x5, {AREA}"); e("li x6, 0xaaa4"); e("sd x6, 8(x5)")     # exceptions that the handler skips: those of irqop
if VM:                                                               # x26 sits 32 bytes before a page boundary
    if IRQ: e("csrci mstatus, 8")                                    # an interrupt would change mepc and the mode to return to
    e("li x5, -1"); e("csrw pmpaddr0, x5"); e("li x5, 0x1f"); e("csrw pmpcfg0, x5")
    def pte(tab, i, tgt, fl): e(f"la x5, {tgt}"); e("srli x5, x5, 2"); e(f"ori x5, x5, {fl}"); e(f"la x6, {tab}"); e(f"sd x5, {8 * i}(x6)")
    pte("pt2", 1, "pt1", 1); pte("pt1", 0, "pt0", 1)
    e("li x5, 0x200000ef"); e("la x6, pt2"); e("sd x5, 16(x6)")        # 1 GiB identity page over RAM
    pte("pt2b", 1, "pt1b", 1); pte("pt1b", 0, "pt0b", 1)
    e("li x5, 0x200000ef"); e("la x6, pt2b"); e("sd x5, 16(x6)")       # RAM is a global page in both spaces
    if IRQ: e("li x5, 0xe7"); e("la x6, pt2"); e("sd x5, 0(x6)"); e("la x6, pt2b"); e("sd x5, 0(x6)")      # devices
    for i in range(3): pte("pt0b", i, f"data-2048+{4096 * R.randrange(3)}", 0xcf)
    for i in range(3): pte("pt0", i, f"data-2048+{4096 * R.randrange(3)}", 0xcf)
    e("la x5, pt2"); e("srli x5, x5, 12"); e("li x6, (8 << 60) | (1 << 44)"); e("or x5, x5, x6"); e("csrw satp, x5"); e("sfence.vma")
    e("li x5, 0x1800"); e("csrc mstatus, x5"); e("li x5, 0x800"); e("csrs mstatus, x5"); e("la x5, 9f"); e("csrw mepc, x5"); e("mret"); out.append("9:")
    e("li x26, 0x40000fe0")
for i in range(32): e(f"li x5, {fpval()}"); e(f"fmv.d.x f{i}, x5")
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
for _ in range(1024): print(f"  .dword {fpval() if R.random() < .5 else R.getrandbits(64)}")
print(".space 4096\nstack:\n.balign 4096\npt0: .space 4096\npt1: .space 4096\npt2: .space 4096\npt0b: .space 4096\npt1b: .space 4096\npt2b: .space 4096")
