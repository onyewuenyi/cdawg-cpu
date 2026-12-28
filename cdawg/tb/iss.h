// iss.h - small RV64IMAFDC+Zfh/Zfa/Zba/Zbb/Zbc/Zbs/Zicond functional model used to check the core's commits.
// It fetches, expands and executes independently of the RTL, and follows traps and the registers that belong to them (trap.h).  Other
// CSR reads, device loads and what a vector instruction computes are taken from the RTL; the architecture tests check those.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>
#include "fpmodel.h"
#include "smp.h"
#include "trap.h"
typedef uint64_t u64; typedef int64_t s64; typedef uint32_t u32; typedef int32_t s32;
typedef unsigned __int128 u128; typedef __int128 s128;
static const u64 RAM_BASE = 0x80000000ull, RAM_SIZE = 128ull << 20;

struct Iss {
  std::vector<uint8_t> ram; u64 x[64]; unsigned fflags; bool vfp = false; int frm; u64 pc;   // x[32..63] are f0..f31
  bool resv; u64 raddr;
  // with several cores: the shared memory, this core's stores that are not in it yet, the one being executed, and what an atomic did
  Smp* g = nullptr; std::deque<Store> pend; Store cur; Atom at; bool rlost = false; std::string bad;
  Priv priv;
  struct Dev { int n = 0; bool we = false; u64 pa = 0, d = 0; } dev;       // a scalar load or store that has just gone to a device
  Iss() : ram(RAM_SIZE + 64) {}
  void reset(u64 e) { memset(x, 0, sizeof x); pc = e; resv = false; fflags = 0; frm = 0; vfp = false; priv = Priv(); }
  bool in(u64 a, int n) const { return a >= RAM_BASE && a + n <= RAM_BASE + RAM_SIZE; }
  u64 rd(u64 a, int n) const { u64 v = 0; if (!in(a, n)) return v;
    if (!g) { memcpy(&v, &ram[a - RAM_BASE], n); return v; }
    memcpy(&v, &g->mem[a - RAM_BASE], n);
    for (auto& s : pend) for (int k = 0; k < s.n; k++) if (s.pa[k] - a < (u64)n) ((uint8_t*)&v)[s.pa[k] - a] = s.b[k];
    return v; }
  void wr(u64 a, u64 v, int n) { if (!in(a, n)) return; if (g) { for (int k = 0; k < n; k++) cur.add(a + k, (uint8_t)(v >> 8 * k)); } else memcpy(&ram[a - RAM_BASE], &v, n); }
  // a load by one of several cores: the RTL's value hv counts if every byte is from this core's newest waiting store to it, or was in
  // memory a moment ago
  u64 seen(u64 a, u64 v, u64 hv, int n) const {
    if (!g || !((v ^ hv) << (64 - 8 * n))) return v;
    for (int k = 0; k < n; k++) { u64 p = tr(a + k, dprv); uint8_t b = (uint8_t)(hv >> 8 * k); bool own = false, ok = false;
      for (auto& s : pend) for (int j = 0; j < s.n; j++) if (s.pa[j] == p) { own = true; ok = s.b[j] == b; }
      if (!(own ? ok : g->was(p, b))) return v; }
    return n == 8 ? hv : hv & ((1ull << 8 * n) - 1); }
  // virtual accesses: the model walks the page tables itself; permissions are left to the architecture tests
  u64 satp = 0, vsatp = 0, hgatp = 0; int prv = 3, dprv = 3; bool virt = false, dvirt = false; int dpmm = 0;
  // one stage; for the second one top is 2: its root table is four pages long
  u64 walk(u64 atp, u64 va, bool g) const {
    if (!(atp >> 63)) return va;
    int top = 2 + (int)(atp >> 60 & 3); u64 base = (atp & ((1ull << 44) - 1)) << 12;
    for (int l = top; l >= 0; l--) {
      u64 pa = base + (va >> (12 + 9 * l) & (g && l == top ? 2047 : 511)) * 8; if (!g && virt2) pa = walk(hgatp, pa, true);
      u64 e = rd(pa, 8), pp = (e >> 10 & ((1ull << 44) - 1)) << 12;
      if (!(e & 1)) return ~0ull;
      if (e & 10) { u64 m = (1ull << (12 + 9 * l + (e >> 63 ? 4 : 0))) - 1; return (pp & ~m) | (va & m); }
      base = pp;
    }
    return ~0ull;
  }
  mutable bool virt2 = false;
  u64 trv(u64 va, int p, bool v) const {
    if (p == 3) return va;
    virt2 = v; u64 a = walk(v ? vsatp : satp, va, false);
    return v && a != ~0ull ? walk(hgatp, a, true) : a;
  }
  // pointer masking: 7 or 16 top bits ignored; they copy the next one when the first stage translates
  u64 tr(u64 va, int p) const {
    if (dpmm) { int n = dpmm == 2 ? 7 : 16; bool on = p != 3 && (dvirt ? vsatp : satp) >> 63; va = on ? (u64)((s64)(va << n) >> n) : va << n >> n; }
    return trv(va, p, dvirt);
  }
  bool vin(u64 a, int n) const { return in(tr(a, dprv), 1) && in(tr(a + n - 1, dprv), 1); }
  u64 vrd(u64 a, int n, int p) const { if ((a & 4095) + n <= 4096) return rd(tr(a, p), n);
    u64 v = 0; for (int k = 0; k < n; k++) v |= rd(tr(a + k, p), 1) << 8 * k; return v; }
  void vwr(u64 a, u64 v, int n) { if ((a & 4095) + n <= 4096) wr(tr(a, dprv), v, n); else for (int k = 0; k < n; k++) wr(tr(a + k, dprv), v >> 8 * k, 1); }
  void store(u64 a, u64 v, int n) { if (vin(a, n)) vwr(a, v, n); else dev = {n, true, tr(a, dprv), n == 8 ? v : v & ((1ull << 8 * n) - 1)}; }
  u32 fetch16(u64 a) const { return (u32)rd(trv(a, prv, virt), 2); }
  static u64 sx(u64 v, int b) { return (u64)((s64)(v << (64 - b)) >> (64 - b)); }
  static u32 b(u32 i, int hi, int lo) { return (i >> lo) & ((1u << (hi - lo + 1)) - 1); }

  // expand a compressed instruction; 0 means illegal
  static u32 I(u32 imm, u32 rs1, u32 f3, u32 rd, u32 op) { return (imm & 0xfff) << 20 | rs1 << 15 | f3 << 12 | rd << 7 | op; }
  static u32 S(u32 imm, u32 rs2, u32 rs1, u32 f3, u32 op) { return b(imm, 11, 5) << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | (imm & 31) << 7 | op; }
  static u32 R(u32 f7, u32 rs2, u32 rs1, u32 f3, u32 rd, u32 op) { return f7 << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | rd << 7 | op; }
  static u32 J(u32 o, u32 rd) { return b(o, 20, 20) << 31 | b(o, 10, 1) << 21 | b(o, 11, 11) << 20 | b(o, 19, 12) << 12 | rd << 7 | 0x6f; }
  static u32 B(u32 o, u32 rs1, u32 f3) { return b(o, 12, 12) << 31 | b(o, 10, 5) << 25 | rs1 << 15 | f3 << 12 | b(o, 4, 1) << 8 | b(o, 11, 11) << 7 | 0x63; }
  static u32 expand(u32 c) {
    u32 rd = b(c, 11, 7), r2 = b(c, 6, 2), p1 = 8 + b(c, 9, 7), p2 = 8 + b(c, 4, 2);
    u32 imm6 = (u32)sx(b(c, 12, 12) << 5 | r2, 6), sh = b(c, 12, 12) << 5 | r2;
    u32 lw = b(c, 5, 5) << 6 | b(c, 12, 10) << 3 | b(c, 6, 6) << 2, ld = b(c, 6, 5) << 6 | b(c, 12, 10) << 3;
    switch ((c & 3) << 3 | b(c, 15, 13)) {
      case 0: { u32 n = b(c, 10, 7) << 6 | b(c, 12, 11) << 4 | b(c, 5, 5) << 3 | b(c, 6, 6) << 2; return n ? I(n, 2, 0, p2, 0x13) : 0; }
      case 1: return I(ld, p1, 3, p2, 7);
      case 5: return S(ld, p2, p1, 3, 0x27);
      case 2: return I(lw, p1, 2, p2, 3);
      case 3: return I(ld, p1, 3, p2, 3);
      case 4: switch (b(c, 12, 10)) {                                     // Zcb
        case 0: return I(b(c, 5, 5) << 1 | b(c, 6, 6), p1, 4, p2, 3);
        case 1: return I(b(c, 5, 5) << 1, p1, b(c, 6, 6) ? 1 : 5, p2, 3);
        case 2: return S(b(c, 5, 5) << 1 | b(c, 6, 6), p2, p1, 0, 0x23);
        case 3: return b(c, 6, 6) ? 0 : S(b(c, 5, 5) << 1, p2, p1, 1, 0x23);
        default: return 0; }
      case 6: return S(lw, p2, p1, 2, 0x23);
      case 7: return S(ld, p2, p1, 3, 0x23);
      case 8: return I(imm6, rd, 0, rd, 0x13);
      case 9: return rd ? I(imm6, rd, 0, rd, 0x1b) : 0;
      case 10: return I(imm6, 0, 0, rd, 0x13);
      case 11: if (rd == 2) { u32 n = (u32)sx(b(c, 12, 12) << 9 | b(c, 4, 3) << 7 | b(c, 5, 5) << 6 | b(c, 2, 2) << 5 | b(c, 6, 6) << 4, 10);
                              return n ? I(n, 2, 0, 2, 0x13) : 0; }
               if (!imm6) return ((rd & 1) && rd < 16) ? 0x13 : 0;        // c.mop.n
               return (imm6 << 12) | rd << 7 | 0x37;
      case 12: switch (b(c, 11, 10)) {
        case 0: return I(sh, p1, 5, p1, 0x13);
        case 1: return I(sh | 0x400, p1, 5, p1, 0x13);
        case 2: return I(imm6, p1, 7, p1, 0x13);
        default: switch (b(c, 12, 12) << 2 | b(c, 6, 5)) {
          case 0: return R(0x20, p2, p1, 0, p1, 0x33); case 1: return R(0, p2, p1, 4, p1, 0x33);
          case 2: return R(0, p2, p1, 6, p1, 0x33);    case 3: return R(0, p2, p1, 7, p1, 0x33);
          case 4: return R(0x20, p2, p1, 0, p1, 0x3b); case 5: return R(0, p2, p1, 0, p1, 0x3b);
          case 6: return R(1, p2, p1, 0, p1, 0x33);
          default: switch (b(c, 4, 2)) {
            case 0: return I(0xff, p1, 7, p1, 0x13);  case 1: return I(0x604, p1, 1, p1, 0x13);
            case 2: return R(4, 0, p1, 4, p1, 0x3b);  case 3: return I(0x605, p1, 1, p1, 0x13);
            case 4: return R(4, 0, p1, 0, p1, 0x3b);  case 5: return I(0xfff, p1, 4, p1, 0x13);
            default: return 0; } } }
      case 13: return J((u32)sx(b(c, 12, 12) << 11 | b(c, 8, 8) << 10 | b(c, 10, 9) << 8 | b(c, 6, 6) << 7 | b(c, 7, 7) << 6 | b(c, 2, 2) << 5
                                | b(c, 11, 11) << 4 | b(c, 5, 3) << 1, 12), 0);
      case 14: case 15: return B((u32)sx(b(c, 12, 12) << 8 | b(c, 6, 5) << 6 | b(c, 2, 2) << 5 | b(c, 11, 10) << 3 | b(c, 4, 3) << 1, 9), p1, b(c, 13, 13));
      case 16: return I(sh, rd, 1, rd, 0x13);
      case 17: return I(b(c, 4, 2) << 6 | b(c, 12, 12) << 5 | b(c, 6, 5) << 3, 2, 3, rd, 7);
      case 21: return S(b(c, 9, 7) << 6 | b(c, 12, 10) << 3, r2, 2, 3, 0x27);
      case 18: return rd ? I(b(c, 3, 2) << 6 | b(c, 12, 12) << 5 | b(c, 6, 4) << 2, 2, 2, rd, 3) : 0;
      case 19: return rd ? I(b(c, 4, 2) << 6 | b(c, 12, 12) << 5 | b(c, 6, 5) << 3, 2, 3, rd, 3) : 0;
      case 20: if (!b(c, 12, 12)) return r2 ? R(0, r2, 0, 0, rd, 0x33) : rd ? I(0, rd, 0, 0, 0x67) : 0;
               return r2 ? R(0, r2, rd, 0, rd, 0x33) : rd ? I(0, rd, 0, 1, 0x67) : 0x00100073;
      case 22: return S(b(c, 8, 7) << 6 | b(c, 12, 9) << 2, r2, 2, 2, 0x23);
      case 23: return S(b(c, 9, 7) << 6 | b(c, 12, 10) << 3, r2, 2, 3, 0x23);
      default: return 0;
    }
  }
  static u64 clmul(u64 a, u64 c, int part) { u128 r = 0; for (int i = 0; i < 64; i++) if (c >> i & 1) r ^= (u128)a << i; return (u64)(r >> (part == 0 ? 0 : part == 1 ? 64 : 63)); }

  // a CSR instruction: what it read has to be right as far as the model knows the register
  void csr(u32 i, u32 d, u64 v, u64 hv) {
    int n = priv.reg(i >> 20), op = i >> 12 & 3; u64 know, now = priv.get(n, know);
    if (d && ((now ^ hv) & know)) { char t[120]; snprintf(t, sizeof t, "CSR %03x reads %llx, not %llx (known bits %llx)", n, (unsigned long long)hv, (unsigned long long)now, (unsigned long long)know); bad = t; }
    if (op == 1 || b(i, 19, 15)) priv.write(n, op, v); }

  struct Out { u32 instr; int rd; u64 val; bool ext; };   // ext: value must come from the RTL
  u32 next() const { u32 i = fetch16(pc); return (i & 3) == 3 ? i | fetch16(pc + 2) << 16 : expand(i); }
  // Can the next instruction raise exception c with this address?  Rights and page tables are the core's word; what is judged is whether
  // the exception belongs to this instruction, or is one that was left over from another
  bool raises(int c, u64 tval) const {
    if (c == 0 || c == 1 || c == 12 || c == 20) return tval - pc < 4;                 // of its fetch
    const u32 i = next(), op = i & 0x7f, f3 = i >> 12 & 7, f7 = i >> 25; const bool st = op == 0x23 || op == 0x27, vec = (op == 7 || op == 0x27) && (f3 == 0 || f3 > 4), hv = op == 0x73 && f3 == 4;
    if (c == 8) return i == 0x73;
    if (c == 3) return i == 0x100073;
    if (c == 2 || c == 22) return (fetch16(pc) & 3) != 3 || !(op == 0x37 || op == 0x17 || op == 0x6f || (op == 0x63 && f3 >> 1 != 1) || (op == 3 && f3 < 7) || (op == 0x23 && f3 < 4) || (op == 0x13 && (f3 & 3) != 1));
    const bool wr = c == 6 || c == 7 || c == 15 || c == 23, cbo = op == 0x0f && f3 == 2;
    if (!(st || op == 3 || op == 7 || op == 0x2f || cbo || hv) || wr != (st || cbo || (op == 0x2f && f7 >> 2 != 2) || (hv && f7 & 1))) return false;
    if (vec || cbo) return true;
    const int n = 1 << (hv ? f7 >> 1 & 3 : f3 & 3); const u64 a = x[i >> 15 & 31] + (st ? sx(f7 << 5 | (i >> 7 & 31), 12) : op == 3 || op == 7 ? sx(i >> 20, 12) : 0);
    return (tval - a) << 16 >> 16 < (u64)n; }                    // pointer masking may have changed the upper 16 bits
  // Execute one instruction; hv is the RTL's result, used when the model cannot know it
  Out step(u64 hv) {
    Out o{0, 0, 0, false}; cur.n = 0; dev.n = 0;
    u32 i = fetch16(pc); int len = 2;
    if ((i & 3) == 3) { i |= fetch16(pc + 2) << 16; len = 4; } else i = expand(i);
    o.instr = i;
    u32 op = i & 0x7f, d = b(i, 11, 7), f3 = b(i, 14, 12), f7 = i >> 25;
    u64 a = x[b(i, 19, 15)], c = x[b(i, 24, 20)], npc = pc + len, r = 0; bool w = true;
    u64 immI = sx(i >> 20, 12), immU = sx(i & 0xfffff000, 32);
    // vector: results are taken from the RTL; the architecture tests check them
    if (op == 0x57 || op == 0x77 || ((op == 7 || op == 0x27) && (f3 == 0 || f3 >= 5))) {
      if (op == 0x57 && (f3 == 1 || f3 == 5)) vfp = true;           // may raise flags: resynchronise when they are next read
      bool toint = op == 0x57 && (f3 == 7 || (f3 == 2 && f7 >> 1 == 0x10)), tofp = op == 0x57 && f3 == 1 && f7 >> 1 == 0x10;
      if (tofp) d += 32;
      if ((toint || tofp) && d) { x[d] = hv; o.rd = d; o.val = hv; o.ext = true; }
      pc = npc; return o;
    }
    switch (op) {
      case 0x37: r = immU; break;
      case 0x17: r = pc + immU; break;
      case 0x6f: r = npc; npc = pc + sx(b(i, 31, 31) << 20 | b(i, 19, 12) << 12 | b(i, 20, 20) << 11 | b(i, 30, 21) << 1, 21); break;
      case 0x67: r = npc; npc = (a + immI) & ~1ull; break;
      case 0x63: { bool t = f3 == 0 ? a == c : f3 == 1 ? a != c : f3 == 4 ? (s64)a < (s64)c : f3 == 5 ? (s64)a >= (s64)c : f3 == 6 ? a < c : a >= c;
                   if (t) npc = pc + sx(b(i, 31, 31) << 12 | b(i, 7, 7) << 11 | b(i, 30, 25) << 5 | b(i, 11, 8) << 1, 13); w = false; break; }
      case 0x03: { u64 ad = a + immI; int n = 1 << (f3 & 3);
                   if (!vin(ad, n)) { o.ext = true; r = hv; dev = {n, false, tr(ad, dprv), 0}; } else { r = seen(ad, vrd(ad, n, dprv), hv, n); if (f3 < 3) r = sx(r, 8 * n); } break; }
      case 0x07: { u64 ad = a + immI; int n = 1 << f3; if (!vin(ad, n)) { o.ext = true; r = hv; dev = {n, false, tr(ad, dprv), 0}; } else { r = seen(ad, vrd(ad, n, dprv), hv, n); if (n < 8) r |= ~0ull << 8 * n; } d += 32; break; }
      case 0x27: store(a + sx(f7 << 5 | d, 12), x[32 + b(i, 24, 20)], 1 << f3); w = false; break;
      case 0x43: case 0x47: case 0x4b: case 0x4f: case 0x53: { bool isint;
        r = Fp::exec(i, x[32 + b(i, 19, 15)], x[32 + b(i, 24, 20)], x[32 + (i >> 27)], a, frm, fflags, isint); if (!isint) d += 32; break; }
      case 0x23: store(a + sx(f7 << 5 | d, 12), c, 1 << f3); w = false; break;
      case 0x13: case 0x1b: case 0x33: case 0x3b: {
        bool W = op & 8, im = !(op & 0x20); u64 z = im ? immI : c; int m = W ? 31 : 63; u32 k = f7;
        if (im && !W) k &= ~1u;                                   // shift amount bit 5
        u32 s = (u32)z & m; bool shf = f3 == 1 || f3 == 5;
        if (im && !shf) k = 0;
        u64 ul = W ? (u32)a : a;
        if (im && shf && k == 0x30 && f3 == 1) switch (i >> 20 & 31) {
            case 0: r = ul ? __builtin_clzll(ul) - (W ? 32 : 0) : m + 1; break;
            case 1: r = ul ? __builtin_ctzll(ul) : m + 1; break;
            case 2: r = __builtin_popcountll(ul); break;
            case 4: r = sx(a, 8); break;
            default: r = sx(a, 16); }
        else if (im && f3 == 5 && (i >> 20) == 0x287) { for (int q = 0; q < 8; q++) if (a >> q * 8 & 255) r |= 255ull << q * 8; }
        else if (im && f3 == 5 && (i >> 20) == 0x6b8) r = __builtin_bswap64(a);
        else if (im && W && f3 == 1 && (k & ~1u) == 4) r = (u64)(u32)a << (i >> 20 & 63);
        else if (!im && k == 1) {
          if (W) { s32 p = (s32)a, q = (s32)c; u32 up = (u32)a, uq = (u32)c; s32 v = 0;
            switch (f3) { case 0: v = (s32)(up * uq); break;
              case 4: v = !q ? -1 : (p == INT32_MIN && q == -1) ? p : p / q; break; case 5: v = uq ? (s32)(up / uq) : -1; break;
              case 6: v = !q ? p : (p == INT32_MIN && q == -1) ? 0 : p % q; break; default: v = uq ? (s32)(up % uq) : p; }
            r = (u64)(s64)v;
          } else { s64 p = (s64)a, q = (s64)c;
            switch (f3) { case 0: r = a * c; break; case 1: r = (u64)(((s128)p * q) >> 64); break;
              case 2: r = (u64)(((s128)p * (s128)(u128)c) >> 64); break; case 3: r = (u64)(((u128)a * c) >> 64); break;
              case 4: r = !q ? ~0ull : (p == INT64_MIN && q == -1) ? a : (u64)(p / q); break; case 5: r = c ? a / c : ~0ull; break;
              case 6: r = !q ? a : (p == INT64_MIN && q == -1) ? 0 : (u64)(p % q); break; default: r = c ? a % c : a; } } }
        else if (!im && k == 5) switch (f3) { case 1: r = clmul(a, c, 0); break; case 2: r = clmul(a, c, 2); break; case 3: r = clmul(a, c, 1); break;
            case 4: r = (s64)a < (s64)c ? a : c; break; case 5: r = a < c ? a : c; break;
            case 6: r = (s64)a < (s64)c ? c : a; break; default: r = a < c ? c : a; }
        else if (!im && k == 0x10) r = ((W ? (u32)a : a) << (f3 >> 1)) + c;
        else if (!im && k == 4) r = f3 == 0 ? (u64)(u32)a + c : (a & 0xffff);
        else if (!im && k == 7) r = (f3 == 5) == (c == 0) ? 0 : a;
        else if (!im && k == 0x20 && f3 >= 4 && f3 != 5) r = f3 == 4 ? ~(a ^ c) : f3 == 6 ? a | ~c : a & ~c;
        else if (shf && k == 0x30) { int t = f3 == 1 ? (m + 1 - s) & m : s;           // rotates
            r = W ? (u32)((u32)a >> t | (u64)(u32)a << (32 - t)) : t ? a >> t | a << (64 - t) : a; }
        else if (shf && k == 0x24) r = f3 == 1 ? a & ~(1ull << s) : a >> s & 1;
        else if (shf && k == 0x34) r = a ^ 1ull << s;
        else if (shf && k == 0x14) r = a | 1ull << s;
        else switch (f3) {
            case 0: r = (!im && k == 0x20) ? a - z : a + z; break;
            case 1: r = a << s; break;
            case 2: r = (s64)a < (s64)z; break;
            case 3: r = a < z; break;
            case 4: r = a ^ z; break;
            case 5: r = k == 0x20 ? (W ? (u64)(s64)((s32)a >> s) : (u64)((s64)a >> s)) : ul >> s; break;
            case 6: r = a | z; break;
            default: r = a & z; }
        bool uwop = W && (((!im) && (k == 0x10 || k == 4)) || (im && f3 == 1 && (k & ~1u) == 4));
        if (W && !uwop) r = sx(r, 32);
        break; }
      case 0x0f: if (f3 == 2 && i >> 20 == 4 && g) { if (!at.v || !at.z || at.pa != (tr(a & ~63ull, dprv))) bad = "cbo.zero did not clear the line"; }
                 else if (f3 == 2 && i >> 20 == 4) for (int k = 0; k < 64; k += 8) vwr((a & ~63ull) + k, 0, 8);        // cbo.zero
                 w = false; break;
      case 0x2f: { int n = 1 << (f3 & 3); u32 f5 = i >> 27; a = tr(a, dprv); u64 old = sx(rd(a, n), 8 * n), q = sx(c, 8 * n);
        if (g) {                                        // the RTL has done it already: judge what it did
          u64 m = n == 8 ? ~0ull : 0xffffffffull; auto done = [&](u64 nv) { return at.v && at.pa == a && at.n == n && !((at.neu ^ nv) & m); };
          if (f5 == 2) { r = sx(seen(x[b(i, 19, 15)], old, hv, n), 8 * n); resv = true; rlost = false; raddr = a >> 3; break; }
          if (f5 == 3) { r = !at.v; if (at.v && !(resv && raddr == a >> 3 && !rlost)) bad = "SC succeeded without a valid reservation";
            else if (at.v && !done(c)) bad = "SC wrote something else"; resv = false; break; }
          old = sx(at.old, 8 * n); }
        if (f5 == 2) { r = old; resv = true; raddr = a >> 3; }
        else if (f5 == 3) { bool ok = resv && raddr == a >> 3 && !(d && hv == 1); if (ok) wr(a, c, n); r = !ok; resv = false; }
        else { u64 v = 0; r = old; u64 uo = n == 4 ? (u32)old : old, uq = n == 4 ? (u32)q : q;
          switch (f5) { case 0: v = old + q; break; case 1: v = q; break; case 4: v = old ^ q; break; case 12: v = old & q; break; case 8: v = old | q; break;
            case 16: v = (s64)old < (s64)q ? old : q; break; case 20: v = (s64)old < (s64)q ? q : old; break;
            case 24: v = uo < uq ? old : q; break; default: v = uo < uq ? q : old; }
          if (!g) wr(a, v, n); else if (!at.v || at.pa != a || at.n != n || (n == 8 ? at.neu != v : (u32)at.neu != (u32)v)) bad = "atomic wrote something else"; }
        break; }
      case 0x73: if (f3 && (i >> 20) >= 1 && (i >> 20) <= 3) {        // fflags, frm, fcsr are modelled
          if (vfp && (i >> 20) != 2 && d) { fflags = hv & 31; vfp = false; }
          u32 n = i >> 20, src = b(i, 19, 15); u64 v = f3 & 4 ? src : a, cur = n == 1 ? fflags : n == 2 ? (u64)frm : (u64)frm << 5 | fflags;
          u64 nv = (f3 & 3) == 1 ? v : (f3 & 3) == 2 ? cur | v : cur & ~v; r = cur;
          if (n == 1) fflags = nv & 31; else if (n == 2) frm = nv & 7; else { fflags = nv & 31; frm = nv >> 5 & 7; }
        } else if (f3 == 4 && !(i >> 31)) { if (f7 & 1) w = false; else { r = hv; o.ext = true; } }     // hypervisor loads and stores: from the RTL
        else if (f3 == 4) r = 0;                                      // may-be operations
        else if (f3) { csr(i, d, f3 & 4 ? b(i, 19, 15) : a, hv); r = hv; o.ext = true; }
        else { w = false; if (i == 0x30200073) npc = priv.mret(); else if (i == 0x10200073) npc = priv.sret(); else if (i == 0x73 || i == 0x100073) bad = "commits without its trap"; } break;
      default: w = false;
    }
    if (w && d) { x[d] = r; o.rd = d; o.val = r; }
    pc = npc;
    if (g) { if (cur.n) pend.push_back(cur); at.v = false; }
    return o;
  }
};
