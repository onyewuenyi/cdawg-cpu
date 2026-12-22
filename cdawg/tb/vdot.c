// vdot.c - the Zvdot4a8i instructions (draft 0.1) against plain C: every form, group size and mask, overlap, tail, and illegal widths.
// Neither Sail nor the checking model knows them.  Ends with tohost = 1, or 2 * (failing step) + 1.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
typedef unsigned long u64; typedef unsigned int u32;
extern volatile u64 tohost;
static u32 a[32], b[32], d[32], r[32], m[4]; static u64 s = 88172645463325252ul; static volatile u64 traps;
static u64 rnd(void) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s; }
static u32 val(void) { u64 k = rnd(); u32 v = rnd(); return k % 4 == 0 ? 0x80808080 : k % 4 == 1 ? 0xffffffff : k % 4 == 2 ? v | 0x80008000 : v; }
static int ext(u32 x, int j, int sg) { x = x >> 8 * j & 255; return sg ? (signed char)x : (int)x; }
static void fail(int n) { tohost = 2 * n + 1; for (;;); }
void trap(void) __attribute__((interrupt("machine"), aligned(4)));
void trap(void) { u64 c, p; __asm__ volatile("csrr %0, mcause; csrr %1, mepc" : "=r"(c), "=r"(p)); if (c != 2) fail(9999); traps++; __asm__ volatile("csrw mepc, %0" : : "r"(p + 4)); }
// vd = v8 (x8), vs2 = v16 (x16), vs1 = v24 (x24) or rs1 = a0; funct7 = funct6, vm
#define VV(f, vm) __asm__ volatile(".insn r 0x57, 2, %0, x8, x24, x16" : : "i"((f) << 1 | (vm)))
#define VX(f, vm) do { register u64 x __asm__("a0") = b[0] | rnd() << 32; __asm__ volatile(".insn r 0x57, 6, %0, x8, %1, x16" : : "i"((f) << 1 | (vm)), "r"(x)); } while (0)
#define ALL(M) case 0: M(0x28, 1); break; case 1: M(0x28, 0); break; case 2: M(0x2a, 1); break; case 3: M(0x2a, 0); break; case 4: M(0x2c, 1); break; case 5: M(0x2c, 0); break;
int main(void) {
  __asm__ volatile("csrw mtvec, %0" : : "r"(trap));
  __asm__ volatile("vsetivli zero, 4, e32, m1, ta, ma"); VV(0x2c, 1); if (traps != 1) fail(4000);     // off after reset
  __asm__ volatile("csrwi 0x7c0, 1"); traps = 0;
  for (int n = 1; n <= 3000; n++) {
    int l = rnd() % 5, vlmax = l == 4 ? 2 : 4 << l, vl = rnd() % (vlmax + 1), f = rnd() % 14, vx = f >= 6, op = f >= 12 ? 3 : (vx ? f - 6 : f) >> 1, vm = f >= 12 ? 13 - f : !((vx ? f - 6 : f) & 1);
    int sa = op == 1 || op == 2, sb = op >= 2, same = rnd() % 8 == 0;          // same: vs1 and vs2 are one register
    for (int i = 0; i < 32; i++) { a[i] = val(); b[i] = same && !vx ? a[i] : val(); d[i] = rnd(); } for (int i = 0; i < 4; i++) m[i] = rnd();
    __asm__ volatile("vl1re8.v v0, (%0); vl8re32.v v8, (%1); vl8re32.v v16, (%2); vl8re32.v v24, (%3)" : : "r"(m), "r"(d), "r"(a), "r"(b) : "memory");
    switch (l) { case 0: __asm__ volatile("vsetvli zero, %0, e32, m1, tu, mu" : : "r"(vl)); break; case 1: __asm__ volatile("vsetvli zero, %0, e32, m2, tu, mu" : : "r"(vl)); break;
      case 2: __asm__ volatile("vsetvli zero, %0, e32, m4, tu, mu" : : "r"(vl)); break; case 3: __asm__ volatile("vsetvli zero, %0, e32, m8, tu, mu" : : "r"(vl)); break;
      default: __asm__ volatile("vsetvli zero, %0, e32, mf2, tu, mu" : : "r"(vl)); }
    if (vx) switch (f - 6) { ALL(VX) case 6: VX(0x2e, 1); break; default: VX(0x2e, 0); } else switch (f) { ALL(VV) default: ; }
    __asm__ volatile("vs8r.v v8, (%0)" : : "r"(r) : "memory");
    for (int i = 0; i < 32; i++) { u32 e = d[i], q = vx ? b[0] : b[i]; if (i < vl && (vm || m[0] >> i & 1)) for (int j = 0; j < 4; j++) e += ext(a[i], j, sa) * ext(q, j, sb); if (r[i] != e) fail(n); }
  }
  // only 32-bit elements, no vector-vector form of vdot4aus, no misaligned groups
  __asm__ volatile("vsetivli zero, 4, e16, m1, ta, ma"); VV(0x2c, 1); if (traps != 1) fail(4001);
  __asm__ volatile("vsetivli zero, 2, e64, m1, ta, ma"); VV(0x28, 1); if (traps != 2) fail(4002);
  __asm__ volatile("vsetivli zero, 4, e8, m1, ta, ma"); VX(0x2a, 1); if (traps != 3) fail(4003);
  __asm__ volatile("vsetivli zero, 4, e32, m1, ta, ma"); VV(0x2e, 1); if (traps != 4) fail(4004);
  __asm__ volatile("vsetivli zero, 4, e32, m2, ta, ma; .insn r 0x57, 2, 0x59, x9, x24, x16"); if (traps != 5) fail(4005);
  __asm__ volatile("vsetivli zero, 4, e32, m1, ta, ma; csrwi 0x7c0, 0"); VV(0x28, 1); if (traps != 6) fail(4006);
  tohost = 1; for (;;); }
__asm__(".section .text.init\n.globl _start\n_start: la sp, stk\n li t0, 0x2200\n csrs mstatus, t0\n call main\n.section .tohost,\"aw\"\n.balign 64\n.globl tohost\ntohost: .dword 0\n"
        ".bss\n.balign 16\n.space 16384\nstk:\n.text\n");
