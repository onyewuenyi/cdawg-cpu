// vkeep.c - vector loads that keep bytes of their old destination (tail or masked elements left undisturbed), while that register is
// still being computed: by a chain of multiplies, by a load that misses the cache, or by the load before.  Such a load starts
// without waiting for the register and must not write before it is there (lsu, L_OLDW).  Every byte of the register group is
// compared with what the loads should leave.  Ends with tohost = 1, or 2 * (failing round + 1) + 1.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned char u8;
extern volatile u64 tohost;
static u64 seed = 0x9e3779b97f4a7c15ul;
static u64 rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed; }
static void fail(int n) { tohost = 2 * n + 1; for (;;); }

#define COLD (1 << 18)
static u8 cold[COLD] __attribute__((aligned(64)));            // more than the first-level cache holds: loads from it are late
static u8 hot[3][192] __attribute__((aligned(64))), init[64] __attribute__((aligned(64))), mul[64], old[64], res[64], mask[8];

// part of the round that runs only if a bit of fl is set
#define IF(bit, body) "andi t2, %[fl], " #bit "\n beqz t2, 1f\n" body "\n1:\n"
// one load of the round: its own length, masked or not.  The type is in the instruction: vsetvl with a register would be run
// alone, and the loads would find every register written
#define LOAD(W, T, n, bit, a) "vsetvli t0, %[vl" #n "], e" #W ", " T "\n andi t2, %[fl], " #bit "\n beqz t2, 1f\n" \
                              "vle" #W ".v v8, (" a "), v0.t\n j 2f\n1: vle" #W ".v v8, (" a ")\n2:\n"
// The register group gets a known value, perhaps late: three multiplies, a load that misses, an add.  What it holds is stored for
// the comparison, which does not make the loads wait.  Then three loads into it, the first with an address that may come up to
// three multiplies late, so that it meets the register at every distance; and the whole group is stored.
#define ROUND(W, T) __asm__ volatile( \
  "vsetvli t0, zero, e8, m4, ta, ma\n vle8.v v8, (%[init])\n vle8.v v16, (%[mul])\n vlm.v v0, (%[m])\n" \
  IF(1, "vmul.vv v8, v8, v16\n vmul.vv v8, v8, v16\n vmul.vv v8, v8, v16") IF(2, "vle8.v v8, (%[c])") IF(4, "vadd.vv v8, v8, v16") \
  "vse8.v v8, (%[old])\n mv t1, %[s1]\n" \
  IF(8, "mul t1, t1, %[one]") IF(16, "mul t1, t1, %[one]\n mul t1, t1, %[one]") \
  LOAD(W, T, 1, 32, "t1") LOAD(W, T, 2, 64, "%[s2]") LOAD(W, T, 3, 128, "%[s3]") \
  "vsetvli t0, zero, e8, m4, ta, ma\n vse8.v v8, (%[res])\n" \
  : : [init] "r"(init), [mul] "r"(mul), [m] "r"(mask), [fl] "r"(fl), [c] "r"(c), [old] "r"(old), [res] "r"(res), [one] "r"(one), \
      [vl1] "r"(vl[0]), [vl2] "r"(vl[1]), [vl3] "r"(vl[2]), [s1] "r"(s[0]), [s2] "r"(s[1]), [s3] "r"(s[2]) : "t0", "t1", "t2", "memory")
// every width, group size and policy has its own copy of the round
#define POL(W, S, L, LM) \
  case S << 5 | L << 2 | 0: ROUND(W, LM ", tu, mu"); break; case S << 5 | L << 2 | 1: ROUND(W, LM ", tu, ma"); break; \
  case S << 5 | L << 2 | 2: ROUND(W, LM ", ta, mu"); break; case S << 5 | L << 2 | 3: ROUND(W, LM ", ta, ma"); break;
#define WIDTH(W, S) POL(W, S, 0, "m1") POL(W, S, 1, "m2") POL(W, S, 2, "m4") POL(W, S, 7, "mf2")

static void round_(int n) {
  static const int width[4] = {8, 16, 32, 64};
  u64 r = rnd(), sew = r % 4, lm = (r >> 2) % 4 == 3 ? 7 : (r >> 2) % 4;       // lm: 0, 1, 2 for one, two, four registers; 7 for half of one
  if (lm == 7 && sew == 3) lm = 0;
  int W = width[sew], eb = W / 8, nreg = lm == 7 ? 1 : 1 << lm;
  u64 max = (lm == 7 ? 8 : 16 * nreg) / eb;
  u64 vta = (r >> 8) % 4 == 0, vma = (r >> 10) % 4 == 0, one = 1;
  // what makes the register late, and the first load's address
  u64 fl = ((r >> 12) % 3 == 0) | ((r >> 14) % 3 == 0) << 1 | ((r >> 16) % 3 == 0) << 2 | (r >> 18 & 3) << 3;
  u64 vl[3], mk[3], mbits = rnd();
  u8 *s[3], *c = cold + ((u64)n * 4160 & (COLD - 4096));
  for (int i = 0; i < 3; i++) {
    u64 q = rnd();
    vl[i] = q % 4 == 0 ? max : q % 4 == 1 ? 0 : (q >> 8) % (max + 1);
    mk[i] = (q >> 16) % 3 == 0; fl |= mk[i] << (5 + i);
    // some cross a line, some miss
    s[i] = (q >> 20) % 4 == 0 ? cold + ((q >> 24) & (COLD - 4096)) + ((q >> 44) & 63) : hot[i] + ((q >> 24) & 127);
  }
  for (int i = 0; i < 64; i += 8) { *(u64 *)&init[i] = rnd(); *(u64 *)&mul[i] = rnd() | 0x0101010101010101ul; }
  if (n % 8 == 0) for (int i = 0; i < 3; i++) for (int j = 0; j < 192; j += 8) *(u64 *)&hot[i][j] = rnd();
  *(u64 *)mask = mbits;
  switch (sew << 5 | lm << 2 | vta << 1 | vma) {
    WIDTH(8, 0) WIDTH(16, 1) WIDTH(32, 2) POL(64, 3, 0, "m1") POL(64, 3, 1, "m2") POL(64, 3, 2, "m4")
  }
  // what the loads should leave: val, or all ones too where a byte is agnostic
  u8 val[64], any[64];
  for (int b = 0; b < 64; b++) { val[b] = old[b]; any[b] = 0; }
  for (int i = 0; i < 3; i++) {
    if (!vl[i]) continue;                                                      // a load of no elements writes nothing at all
    for (int b = 0; b < 16 * nreg; b++) {
      u64 e = b / eb;
      if (e < vl[i]) { if (!mk[i] || (mbits >> e & 1)) { val[b] = s[i][b]; any[b] = 0; } else if (vma) any[b] = 1; }
      else if (vta) any[b] = 1;
    }
  }
  for (int b = 0; b < 64; b++) if (res[b] != val[b] && !(any[b] && res[b] == 0xff)) fail(n + 1);
}

int main(void) {
  for (int i = 0; i < COLD; i += 8) *(u64 *)&cold[i] = i * 0x9e3779b97f4a7c15ul + 3;
  for (int n = 0; n < 1200; n++) round_(n);
  tohost = 1; for (;;);
}
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x6600\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
