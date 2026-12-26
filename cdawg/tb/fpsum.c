// fpsum.c - sums that add to themselves, in the orders the pipes can meet them: the addend of a multiply-add, an add or a subtract may
// come straight from the operation before it (flate and vlate in ooo_pkg).  The simulator's model checks every scalar result.  The
// vector results and their flags are compared here with the scalar ones.  Ends with tohost = 1, or 2 * (failing step) + 1.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32;
extern volatile u64 tohost;
static u64 seed = 88172645463325252ul;
static u64 rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
static void fail(int n) { tohost = 2 * n + 1; for (;;); }
static const u64 special[] = {0, 0x8000000000000000ul, 0x7ff0000000000000ul, 0xfff0000000000000ul, 0x7ff8000000000000ul, 0x7ff4000000000000ul,
  1, 0x000fffffffffffff, 0x0010000000000000ul, 0x7feffffffffffffful, 0x3ff0000000000000ul, 0xbff0000000000000ul, 0x3ca0000000000000ul,
  0x4340000000000000ul, 0x3ff0000000000001ul, 0xbfefffffffffffff, 0xffffffff3f800000ul, 0xffffffff7f800000ul, 0xffffffff00000001ul,
  0xffffffff7fc00000ul, 0xffffffff7fa00000ul, 0x3f800000ul, 0xffffffffffff3c00ul, 0xffffffffffff7c00ul, 0xffffffffffff0001ul, 0xffffffffffff7e00ul};
static u64 v[8];
static u64 pick(void) {
  u64 r = rnd();
  switch (r % 7) {
    case 0: return special[(r >> 8) % (sizeof special / sizeof *special)];
    case 1: return (r & 0x800fffffffffffff) | 0x3ff0000000000000ul;                               // near one
    case 2: return 0xffffffff00000000ul | (r >> 32);                                              // a single
    case 3: return 0xffffffffffff0000ul | (r >> 48);                                              // a half
    case 4: return (r & 0x800ffffffffffffful) | ((u64)(1023 + (int)((r >> 52) % 9) - 4) << 52);   // close exponents: sums cancel
    default: return r;
  }
}

static void scalar(void) {
  for (int i = 0; i < 8; i++) v[i] = pick();
  u64 frm = rnd() % 5, k = rnd() % 13 + 1;
  __asm__ volatile(
    "csrw frm, %[frm]\n"
    "fld fa0, 0(%[v])\n fld fa1, 8(%[v])\n fld fa2, 16(%[v])\n fld fa3, 24(%[v])\n fld ft0, 32(%[v])\n fld ft1, 40(%[v])\n fld fa4, 48(%[v])\n fld fa5, 56(%[v])\n"
    // one chain, the addend alone
    "fmadd.d ft0, fa0, fa1, ft0\n fmadd.d ft0, fa2, fa3, ft0\n fmadd.d ft0, fa0, fa3, ft0\n fmadd.d ft0, fa1, fa2, ft0\n fmadd.d ft0, fa4, fa5, ft0\n"
    "fmsub.d ft0, fa0, fa1, ft0\n fnmsub.d ft0, fa2, fa3, ft0\n fnmadd.d ft0, fa0, fa3, ft0\n fmadd.d ft0, fa1, fa2, ft0, rtz\n fmadd.d ft0, fa1, fa2, ft0, rup\n"
    // the sum is also a factor
    "fmadd.d ft0, ft0, fa1, ft0\n fmadd.d ft0, fa0, ft0, ft0\n fmadd.d ft0, ft0, ft0, ft0\n fmadd.d ft0, ft0, fa2, fa3\n fmadd.d ft0, fa0, fa1, ft0\n"
    // adds and subtracts, in both orders
    "fadd.d ft0, ft0, fa0\n fadd.d ft0, ft0, fa1\n fadd.d ft0, fa2, ft0\n fadd.d ft0, fa3, ft0\n fadd.d ft0, ft0, ft0\n fsub.d ft0, fa0, ft0\n fsub.d ft0, ft0, fa1\n"
    "fsub.d ft0, fa2, ft0, rdn\n fadd.d ft0, ft0, fa3, rmm\n fmul.d ft0, ft0, fa4\n fadd.d ft0, ft0, fa5\n fmadd.d ft0, fa4, fa5, ft0\n"
    // two chains at once, then crossed
    "fmadd.d ft0, fa0, fa1, ft0\n fmadd.d ft1, fa2, fa3, ft1\n fmadd.d ft0, fa2, fa1, ft0\n fmadd.d ft1, fa0, fa3, ft1\n fmadd.d ft0, fa4, fa1, ft0\n fmadd.d ft1, fa5, fa3, ft1\n"
    "fmadd.d ft0, fa0, fa1, ft1\n fmadd.d ft1, fa2, fa3, ft0\n fmadd.d ft0, fa2, fa1, ft1\n fmadd.d ft1, fa0, fa3, ft0\n fadd.d ft0, ft1, ft0\n fadd.d ft1, ft1, ft0\n"
    // a factor that comes late, by one to many cycles: the sum then waits for it
    "mul t0, %[k], %[k]\n fcvt.d.l ft2, t0\n fmadd.d ft0, ft2, fa1, ft0\n fmadd.d ft0, fa0, fa1, ft0\n"
    "div t0, t0, %[k]\n fcvt.d.l ft2, t0\n fmadd.d ft0, fa0, ft2, ft0\n fadd.d ft0, ft0, ft2\n"
    "fdiv.d ft2, fa0, fa1\n fmadd.d ft0, fa2, fa3, ft2\n fmadd.d ft0, fa2, fa3, ft0\n fsqrt.d ft2, fa4\n fadd.d ft0, ft0, ft2\n fadd.d ft0, ft0, fa1\n"
    // one and two instructions between the links of the chain
    "fmadd.d ft0, fa0, fa1, ft0\n addi t0, t0, 1\n fmadd.d ft0, fa2, fa3, ft0\n addi t0, t0, 1\n addi t0, t0, 1\n fmadd.d ft0, fa0, fa3, ft0\n fmv.x.d t1, ft0\n"
    "fmadd.d ft0, fa0, fa1, ft0\n fmul.d ft2, fa0, fa1\n fmul.d ft3, fa2, fa3\n fmadd.d ft0, fa2, fa3, ft0\n fadd.d ft2, ft2, ft3\n fmadd.d ft0, ft2, ft3, ft0\n"
    // singles: what the doubles left is not a single; then a chain of real ones
    "fmadd.s ft0, fa0, fa1, ft0\n fmadd.s ft0, fa2, fa3, ft0\n fcvt.s.d ft0, fa0\n fcvt.s.d ft2, fa1\n fcvt.s.d ft3, fa2\n fmadd.s ft0, ft2, ft3, ft0\n fmadd.s ft0, ft3, ft2, ft0\n"
    "fadd.s ft0, ft0, ft2\n fadd.s ft0, ft3, ft0\n fsub.s ft0, ft2, ft0\n fnmsub.s ft0, ft2, ft3, ft0\n fmadd.d ft0, fa0, fa1, ft0\n fmadd.s ft0, ft2, ft3, ft0\n fadd.s ft0, ft0, fa4\n"
    // halves
    "fcvt.h.d ft0, fa0\n fcvt.h.d ft2, fa1\n fcvt.h.d ft3, fa2\n fmadd.h ft0, ft2, ft3, ft0\n fmadd.h ft0, ft3, ft2, ft0\n fadd.h ft0, ft0, ft2\n fadd.h ft0, ft3, ft0\n fmadd.s ft0, ft2, ft3, ft0\n"
    "fmadd.h ft0, fa0, fa1, ft0\n fadd.h ft0, ft0, fa5\n"
    // results that go to integer registers, and other work on the sum, in between
    "fmadd.d ft0, fa0, fa1, fa2\n feq.d t1, ft0, fa0\n fmadd.d ft0, fa2, fa3, ft0\n fcvt.l.d t1, ft0, rtz\n fmadd.d ft0, fa0, fa3, ft0\n fclass.d t1, ft0\n fsgnjn.d ft0, ft0, fa1\n fmadd.d ft0, fa1, fa2, ft0\n"
    "frflags t1\n"
    : : [v] "r"(v), [frm] "r"(frm), [k] "r"(k) : "t0", "t1", "fa0", "fa1", "fa2", "fa3", "fa4", "fa5", "ft0", "ft1", "ft2", "ft3", "memory");
}

// Vector multiply-adds that add to their destination, one after another, some under a mask, with a tail that must keep its value.
// kind: 0 vfmacc, 1 vfnmacc, 2 vfmsac, 3 vfnmsac; N of them in a chain.  The scalar chain does the same to each element that is written.
#define N 8
static float  fa[8], fb[8], fc[8], fr[8], fx[8];
static double da[4], db[4], dc[4], dr[4], dx[4];
static unsigned char mask[8];
static u32 f32(void) { u64 r = pick(); return r >> 32 == 0xffffffff ? (u32)r : (u32)(r >> 7) ^ (u32)r; }
// the scalar instruction that does to one element what each vector one does: fmadd, fnmadd, fmsub, fnmsub
#define S4(t, sfx, pre) \
  t r; switch (kind) { \
    case 0:  __asm__ volatile(pre "fmadd."  sfx " %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break; \
    case 1:  __asm__ volatile(pre "fnmadd." sfx " %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break; \
    case 2:  __asm__ volatile(pre "fmsub."  sfx " %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break; \
    default: __asm__ volatile(pre "fnmsub." sfx " %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break; \
  } return r;
static float  step32(int kind, float a, float b, float c)    { S4(float, "s", "") }
static double step64(int kind, double a, double b, double c) { S4(double, "d", "") }
// two singles multiplied as doubles and added to a double
static double stepw(int kind, float a, float b, double c) {
  double r; switch (kind) {
    case 0:  __asm__ volatile("fcvt.d.s ft8, %1\n fcvt.d.s ft9, %2\n fmadd.d %0, ft8, ft9, %3"  : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break;
    case 1:  __asm__ volatile("fcvt.d.s ft8, %1\n fcvt.d.s ft9, %2\n fnmadd.d %0, ft8, ft9, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break;
    case 2:  __asm__ volatile("fcvt.d.s ft8, %1\n fcvt.d.s ft9, %2\n fmsub.d %0, ft8, ft9, %3"  : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break;
    default: __asm__ volatile("fcvt.d.s ft8, %1\n fcvt.d.s ft9, %2\n fnmsub.d %0, ft8, ft9, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c) : "ft8", "ft9"); break;
  } return r;
}
#define OP(k, m) "beqz %[m" #k "], 1f\n" m ", v0.t\n j 2f\n 1: " m "\n 2:\n"
#define ONE(k, d, s1, s2) \
  "li t1, 1\n beq %[k" #k "], t1, 11f\n li t1, 2\n beq %[k" #k "], t1, 12f\n li t1, 3\n beq %[k" #k "], t1, 13f\n" \
  OP(k, "vfmacc.vv " d ", " s1 ", " s2) "j 19f\n 11:\n" OP(k, "vfnmacc.vv " d ", " s1 ", " s2) "j 19f\n 12:\n" \
  OP(k, "vfmsac.vv " d ", " s1 ", " s2) "j 19f\n 13:\n" OP(k, "vfnmsac.vv " d ", " s1 ", " s2) "19:\n"
static u64 flags(void) { u64 f; __asm__ volatile("frflags %0" : "=r"(f)); return f; }
static void clear(void) { __asm__ volatile("csrw fflags, zero"); }

static void vector(int round) {
  u64 kind[N], msk[N], frm = rnd() % 5, vl, fv, fs;
  int wide = round % 3 == 2, dbl = round % 3 == 1;          // single into double; double; else single
  u64 max = dbl ? 4 : 8;                                    // elements in two registers
  for (int i = 0; i < 8; i++) { *(u32 *)&fa[i] = f32(); *(u32 *)&fb[i] = f32(); *(u32 *)&fc[i] = f32(); }
  for (int i = 0; i < 4; i++) { *(u64 *)&da[i] = pick(); *(u64 *)&db[i] = pick(); *(u64 *)&dc[i] = pick(); }
  for (int k = 0; k < N; k++) { kind[k] = rnd() % 4; msk[k] = rnd() % 3 == 0; }
  mask[0] = rnd(); vl = rnd() % 4 == 0 ? max : rnd() % (max + 1);
  if (wide) max = 4;
  if (wide && vl > 4) vl = 4;
  __asm__ volatile("csrw frm, %0" : : "r"(frm));
  clear();
  if (wide)                                                 // 4 singles in one register into 4 doubles in two
    __asm__ volatile(
      "vsetivli zero, 4, e64, m2, ta, ma\n vle64.v v12, (%[c])\n vsetivli zero, 4, e32, m1, ta, ma\n vle32.v v8, (%[a])\n vle32.v v9, (%[b])\n vlm.v v0, (%[m])\n"
      "vsetvli zero, %[vl], e32, m1, tu, mu\n"
      OP(0, "vfwmacc.vv v12, v8, v9") OP(1, "vfwnmacc.vv v12, v8, v9") OP(2, "vfwmacc.vv v12, v9, v8") OP(3, "vfwmsac.vv v12, v8, v9")
      OP(4, "vfwnmsac.vv v12, v8, v9") OP(5, "vfwmacc.vv v12, v8, v9") OP(6, "vfwmacc.vv v12, v8, v8") OP(7, "vfwnmsac.vv v12, v9, v8")
      "vsetivli zero, 4, e64, m2, ta, ma\n vse64.v v12, (%[r])\n"
      : : [a] "r"(fa), [b] "r"(fb), [c] "r"(dc), [r] "r"(dr), [m] "r"(mask), [vl] "r"(vl), [m0] "r"(msk[0]), [m1] "r"(msk[1]), [m2] "r"(msk[2]),
          [m3] "r"(msk[3]), [m4] "r"(msk[4]), [m5] "r"(msk[5]), [m6] "r"(msk[6]), [m7] "r"(msk[7]) : "t1", "memory");
  else if (dbl)
    __asm__ volatile(
      "vsetivli zero, 4, e64, m2, ta, ma\n vle64.v v12, (%[c])\n vle64.v v8, (%[a])\n vle64.v v10, (%[b])\n vlm.v v0, (%[m])\n"
      "vsetvli zero, %[vl], e64, m2, tu, mu\n"
      ONE(0, "v12", "v8", "v10") ONE(1, "v12", "v8", "v10") ONE(2, "v12", "v10", "v8") ONE(3, "v12", "v8", "v10")
      ONE(4, "v12", "v8", "v10") ONE(5, "v12", "v8", "v10") ONE(6, "v12", "v8", "v10") ONE(7, "v12", "v10", "v8")
      "vsetivli zero, 4, e64, m2, ta, ma\n vse64.v v12, (%[r])\n"
      : : [a] "r"(da), [b] "r"(db), [c] "r"(dc), [r] "r"(dr), [m] "r"(mask), [vl] "r"(vl), [m0] "r"(msk[0]), [m1] "r"(msk[1]), [m2] "r"(msk[2]),
          [m3] "r"(msk[3]), [m4] "r"(msk[4]), [m5] "r"(msk[5]), [m6] "r"(msk[6]), [m7] "r"(msk[7]), [k0] "r"(kind[0]), [k1] "r"(kind[1]),
          [k2] "r"(kind[2]), [k3] "r"(kind[3]), [k4] "r"(kind[4]), [k5] "r"(kind[5]), [k6] "r"(kind[6]), [k7] "r"(kind[7]) : "t1", "memory");
  else
    __asm__ volatile(
      "vsetivli zero, 8, e32, m2, ta, ma\n vle32.v v12, (%[c])\n vle32.v v8, (%[a])\n vle32.v v10, (%[b])\n vlm.v v0, (%[m])\n"
      "vsetvli zero, %[vl], e32, m2, tu, mu\n"
      ONE(0, "v12", "v8", "v10") ONE(1, "v12", "v8", "v10") ONE(2, "v12", "v10", "v8") ONE(3, "v12", "v8", "v10")
      ONE(4, "v12", "v8", "v10") ONE(5, "v12", "v8", "v10") ONE(6, "v12", "v8", "v10") ONE(7, "v12", "v10", "v8")
      "vsetivli zero, 8, e32, m2, ta, ma\n vse32.v v12, (%[r])\n"
      : : [a] "r"(fa), [b] "r"(fb), [c] "r"(fc), [r] "r"(fr), [m] "r"(mask), [vl] "r"(vl), [m0] "r"(msk[0]), [m1] "r"(msk[1]), [m2] "r"(msk[2]),
          [m3] "r"(msk[3]), [m4] "r"(msk[4]), [m5] "r"(msk[5]), [m6] "r"(msk[6]), [m7] "r"(msk[7]), [k0] "r"(kind[0]), [k1] "r"(kind[1]),
          [k2] "r"(kind[2]), [k3] "r"(kind[3]), [k4] "r"(kind[4]), [k5] "r"(kind[5]), [k6] "r"(kind[6]), [k7] "r"(kind[7]) : "t1", "memory");
  fv = flags(); clear();
  // the same, one element at a time
  static const int wk[N] = {0, 1, 0, 2, 3, 0, 0, 3};        // the kinds of the widening chain, and where it uses one factor twice
  for (u64 i = 0; i < max; i++) {
    double d = dc[i & 3]; float f = fc[i];
    for (int k = 0; k < N; k++) {
      if (i >= vl || (msk[k] && !(mask[0] >> i & 1))) continue;
      if (wide) d = stepw(wk[k], fa[i], k == 6 ? fa[i] : fb[i], d);
      else if (dbl) d = step64(kind[k], da[i & 3], db[i & 3], d);
      else f = step32(kind[k], fa[i], fb[i], f);
    }
    dx[i & 3] = d; fx[i] = f;
  }
  fs = flags();
  for (u64 i = 0; i < max; i++)
    if (wide || dbl ? *(u64 *)&dr[i & 3] != *(u64 *)&dx[i & 3] : *(u32 *)&fr[i] != *(u32 *)&fx[i]) fail(1000 + round);
  if (fv != fs) fail(3000 + round);
}

int main(void) {
  for (int n = 0; n < 400; n++) scalar();
  for (int n = 0; n < 600; n++) vector(n);
  tohost = 1; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x6600\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
