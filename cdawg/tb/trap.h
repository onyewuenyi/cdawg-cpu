// trap.h - what traps, the returns from them and CSR writes do to the privileged state, as the checking model follows it
// From this the model knows where a core has to go on after a trap, an MRET or an SRET, what the trap registers read, and which interrupt
// has to be taken, and when.  One source it cannot see coming: a performance counter that overflows (interrupt 13).
// Legal values are those of this core (rtl/ooo/csr.sv).
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <cstdint>
struct Priv {
  typedef uint64_t u64;
  static const u64 SI = 0x2222, VI = 0x444;                    // interrupts for supervisors and for guests
  struct Lev { u64 tvec = 0, scratch = 0, epc = 0, cause = 0, tval = 0; bool ie = false, pie = false; int pp = 0; } m, s, v;  // M, HS, VS
  u64 mie = 0, mideleg = VI, medeleg = 0, hideleg = 0, hedeleg = 0, soft = 0, hvip = 0, menvcfg = 0, henvcfg = 0;
  u64 stimecmp = ~0ull, vstimecmp = 0, htimedelta = 0;
  int prv = 3; bool virt = false, mpv = false, spv = false, spvp = false;

  // the register that an address means: a guest's s registers are the vs ones
  int reg(int n) const {
    return virt && (n == 0x100 || n == 0x104 || n == 0x105 || (n >= 0x140 && n <= 0x144) || n == 0x14d) ? (n & 0xcff) | 0x200 : n; }
  static u64 bits(const Lev& l) { return (u64)l.ie << 1 | (u64)l.pie << 5 | (u64)(l.pp & 1) << 8; }
  // What register n holds.  know: the bits that the model follows; 0 for a register that it does not
  u64 get(int n, u64& know) const {
    know = ~0ull;
    if (n >> 8 == 3 || n >> 8 == 1 || n >> 8 == 2) { const Lev& l = n >> 8 == 3 ? m : n >> 8 == 1 ? s : v;
      switch (n & 255) {
        case 5: return l.tvec; case 0x40: return l.scratch; case 0x41: return l.epc; case 0x42: return l.cause; case 0x43: return l.tval; } }
    switch (n) {
      case 0x300: know = 1ull << 39 | 0x19aa; return (u64)mpv << 39 | (u64)m.pp << 11 | bits(s) | (u64)m.ie << 3 | (u64)m.pie << 7;
      case 0x100: know = 0x122; return bits(s);
      case 0x200: know = 0x122; return bits(v);
      case 0x600: know = 0x180; return (u64)spvp << 8 | (u64)spv << 7;
      case 0x302: return medeleg; case 0x303: return mideleg; case 0x602: return hedeleg; case 0x603: return hideleg;
      case 0x304: return mie; case 0x104: return mie & mideleg & SI; case 0x604: return mie & VI;
      case 0x204: return (mie & mideleg & hideleg & VI) >> 1;
      case 0x14d: return stimecmp; case 0x24d: return vstimecmp; case 0x605: return htimedelta; }
    know = 0; return 0; }
  // a CSR instruction writes v (op 1), sets the bits of v (2) or clears them (3)
  void write(int n, int op, u64 x) {
    u64 know, old = get(n, know);
    if (n == 0x344 || n == 0x144 || n == 0x644) old = soft; else if (n == 0x244) old = soft >> 1; else if (n == 0x645) old = hvip | (soft & 4);
    else if (n == 0x30a) old = menvcfg; else if (n == 0x60a) old = henvcfg;
    u64 d = op == 1 ? x : op == 2 ? old | x : old & ~x, hidel = hideleg & mideleg;
    auto keep = [](u64 a, u64 b, u64 k) { return (a & ~k) | (b & k); };
    if (n >> 8 == 3 || n >> 8 == 1 || n >> 8 == 2) { Lev& l = n >> 8 == 3 ? m : n >> 8 == 1 ? s : v;
      switch (n & 255) {
        case 5: l.tvec = d & ~2ull; return; case 0x40: l.scratch = d; return; case 0x41: l.epc = d & ~1ull; return;
        case 0x42: l.cause = d; return; case 0x43: l.tval = d; return; } }
    auto low = [&](Lev& l) { l.ie = d >> 1 & 1; l.pie = d >> 5 & 1; l.pp = d >> 8 & 1; };
    switch (n) {
      case 0x300: low(s); m.ie = d >> 3 & 1; m.pie = d >> 7 & 1; if ((d >> 11 & 3) != 2) m.pp = d >> 11 & 3; mpv = d >> 39 & 1; break;
      case 0x100: low(s); break; case 0x200: low(v); break;
      case 0x600: spvp = d >> 8 & 1; spv = d >> 7 & 1; break;
      case 0x302: medeleg = d & 0xf0b7fe; break; case 0x303: mideleg = (d & SI) | VI; break;
      case 0x602: hedeleg = d & 0xb1ff; break; case 0x603: hideleg = d & VI; break;
      case 0x304: mie = d & 0x2eee; break; case 0x104: mie = keep(mie, d, mideleg & SI); break;
      case 0x204: mie = keep(mie, d << 1, hidel & VI); break; case 0x604: mie = keep(mie, d, VI); break;
      case 0x344: soft = d & (SI | 4); break; case 0x144: soft = keep(soft, d, mideleg & 0x2002); break;
      case 0x244: soft = keep(soft, d << 1, hidel & 4); break; case 0x644: soft = keep(soft, d, 4); break;
      case 0x645: hvip = d & 0x440; soft = keep(soft, d, 4); break;
      case 0x30a: menvcfg = d; break; case 0x60a: henvcfg = d & (menvcfg | ~(1ull << 63)); break;
      case 0x14d: stimecmp = d; break; case 0x24d: vstimecmp = d; break; case 0x605: htimedelta = d; break; } }

  // the pending interrupts, from the lines that come in from outside (bits 3, 7, 9 and 11), the time and what software has set
  u64 pending(u64 lines, u64 time) const {
    bool st = menvcfg >> 63 ? time >= stimecmp : soft >> 5 & 1, vt = hvip >> 6 & 1 || ((menvcfg & henvcfg) >> 63 && time + htimedelta >= vstimecmp);
    return lines | (soft & 0x2206) | (hvip & 0x400) | (u64)st << 5 | (u64)vt << 6; }
  // those among them that may be taken now, by M, by HS or by the guest: the first group that is not empty counts
  void groups(u64 up, u64 g[3]) const {
    u64 p = up & mie;
    g[0] = prv != 3 || m.ie ? p & ~mideleg : 0; g[1] = virt || prv == 0 || (prv == 1 && s.ie) ? p & mideleg & ~hideleg : 0;
    g[2] = virt && (prv == 0 || v.ie) ? p & mideleg & hideleg & VI : 0; }
  // the one that has to be taken, by its number for whoever takes it, or -1
  int due(u64 up) const {
    u64 g[3]; groups(up, g); u64 x = g[0] ? g[0] : g[1] ? g[1] : g[2] >> 1;
    for (int k : {11, 3, 7, 9, 1, 5, 10, 2, 6, 13}) if (x >> k & 1) return k;
    return -1; }
  // a trap in front of the instruction at pc: returns where the handler is
  u64 trap(bool intr, int c, u64 tval, u64 pc, u64 up) {
    bool hs, vs; u64 g[3];
    if (intr) { groups(up, g); hs = !g[0]; vs = hs && !g[1] && c != 13; }
    else { if (c == 8) c = virt && prv == 1 ? 10 : 8 + prv; hs = prv != 3 && medeleg >> c & 1; vs = hs && virt && hedeleg >> c & 1; }
    if (intr && c == 13) hs = mideleg >> 13 & 1;
    Lev& l = vs ? v : hs ? s : m;
    l.epc = pc & ~1ull; l.cause = (u64)intr << 63 | (u64)c; l.tval = intr ? 0 : tval; l.pie = l.ie; l.ie = false; l.pp = prv;
    if (!vs) { if (hs) { spv = virt; if (virt) spvp = prv & 1; } else mpv = virt; virt = false; }
    prv = vs || hs ? 1 : 3;
    return (l.tvec & ~3ull) + (intr && l.tvec & 1 ? 4 * (u64)c : 0); }
  // MRET and SRET: return where the core goes on
  u64 mret() { prv = m.pp; m.ie = m.pie; m.pie = true; m.pp = 0; if (prv != 3) virt = mpv; mpv = false; return m.epc; }
  u64 sret() { Lev& l = virt ? v : s; prv = l.pp & 1; l.ie = l.pie; l.pie = true; l.pp = 0; if (!virt) { virt = spv; spv = false; } return l.epc; }
};
