// main.cpp - Verilator harness for the CDAWG core: memory with latency, devices, lock-step checking
// +vund: vector elements that may be filled with ones keep their value instead, as in Sail
// usage: Vcdawg_top [+max=N] [+lat=N] [+nocheck] [+stats] [+trace=N] [+from=cycle] [+sig=file] elf...
//    or: Vcdawg_top +load=file@addr ... +boot=addr +dtb=addr [+until=text] [+input=text]
// With several cores, +harts=N starts only the first N.
// The second form starts firmware as a boot loader would (a0 = hart number, a1 = device tree) and passes when the console prints the text.
// +input is typed on the console, the part after each | once the text before it has been printed: "login:|root\\n" waits for login:.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#include "Vcdawg_top.h"
#include "verilated.h"
#include "iss.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <iterator>
#include <string>
using std::string; using std::vector;
#ifndef NC
#define NC 1
#endif
// element k of a packed array port, w bits each: the simulator stores ports as little-endian words
template <class T> static u64 el(const T& port, int k, int w) {
  u64 v = 0; size_t bit = (size_t)k * w, by = bit >> 3; const uint8_t* p = (const uint8_t*)&port;
  memcpy(&v, p + by, std::min<size_t>(8, sizeof(T) - by)); v >>= bit & 7; return w == 64 ? v : v & ((1ull << w) - 1); }
// what the harness keeps for each core
struct Hart { Iss iss; u64 inst = 0, last = 0, cmp = ~0ull; bool resync = false; };

// interrupt controller with the SiFive register layout, and the UART's transmit interrupt as source 10
struct Plic {
  static const int C = 2 * NC;               // a machine and a supervisor context for each core
  u32 pri[32] = {0}, pend = 0, en[C] = {0}, th[C] = {0}, busy = 0;
  void src(u32 lines) { pend |= lines & ~busy; }
  int best(int c) const { int b = 0; for (int i = 1; i < 32; i++) if ((pend & en[c]) >> i & 1 && pri[i] > (b ? pri[b] : 0)) b = i; return b; }
  bool irq(int c) const { int b = best(c); return b && pri[b] > th[c]; }
  u32 read(u32 o) {
    if (o < 128) return pri[o / 4]; if (o == 0x1000) return pend;
    if (o >= 0x2000 && o < 0x2000 + 0x80 * C) return o & 0x7f ? 0 : en[(o - 0x2000) >> 7];
    if (o >= 0x200000 && o < 0x200000 + 0x1000 * C) { int c = (o - 0x200000) >> 12;
      if (!(o & 0xfff)) return th[c]; if ((o & 0xfff) == 4) { int b = best(c); if (b) { pend &= ~(1u << b); busy |= 1u << b; } return b; } }
    return 0; }
  void write(u32 o, u32 v) {
    if (o >= 4 && o < 128) pri[o / 4] = v & 7; else if (o >= 0x2000 && o < 0x2000 + 0x80 * C) { if (!(o & 0x7f)) en[(o - 0x2000) >> 7] = v & ~1u; }
    else if (o >= 0x200000 && o < 0x200000 + 0x1000 * C) { if (!(o & 0xfff)) th[(o - 0x200000) >> 12] = v & 7; else if ((o & 0xfff) == 4) busy &= ~(1u << (v & 31)); } }
};
// 16550 serial port.  A character is sent at once, so the transmitter is always empty
struct Uart {
  u32 ier = 0, lcr = 0, mcr = 0, scr = 0, dll = 0, dlm = 0, fcr = 0; std::deque<int> rx; string out;
  bool irq() const { return (ier & 2) || (ier & 1 && !rx.empty()); }
  u32 read(int o) {
    switch (o) {
      case 0: if (lcr & 128) return dll; if (rx.empty()) return 0; { int c = rx.front(); rx.pop_front(); return c; }
      case 1: return lcr & 128 ? dlm : ier;
      case 2: return (ier & 1 && !rx.empty() ? 4 : ier & 2 ? 2 : 1) | (fcr & 1 ? 0xc0 : 0);
      case 3: return lcr; case 4: return mcr; case 5: return 0x60 | !rx.empty();
      case 6: return mcr & 16 ? (mcr & 2) << 3 | (mcr & 1) << 5 | (mcr & 12) << 4 : 0xb0;      // loop back, or a ready partner
      default: return scr; } }
  void write(int o, u32 v) {
    v &= 255;
    switch (o) {
      case 0: if (lcr & 128) dll = v; else if (!(mcr & 16)) { putchar((int)v); out += (char)v; if (v == '\n') fflush(stdout); } break;
      case 1: if (lcr & 128) dlm = v; else ier = v & 15; break;
      case 2: fcr = v; if (v & 2) rx.clear(); break;
      case 3: lcr = v; break; case 4: mcr = v & 31; break; case 7: scr = v; break; default: break; } }
};
static bool load_bin(const string& fn, u64 a, vector<uint8_t>& ram) {
  std::ifstream f(fn, std::ios::binary); vector<char> v((std::istreambuf_iterator<char>(f)), {});
  if (v.empty() || a < RAM_BASE || a + v.size() > RAM_BASE + RAM_SIZE) return false;
  memcpy(&ram[a - RAM_BASE], v.data(), v.size()); return true;
}
struct Elf { u64 entry = 0, tohost = 0, sigb = 0, sige = 0; };
static bool load_elf(const char* fn, vector<uint8_t>& ram, Elf& e) {
  std::ifstream f(fn, std::ios::binary); vector<char> v((std::istreambuf_iterator<char>(f)), {});
  if (v.size() < 64 || memcmp(v.data(), "\x7f""ELF\x02", 5)) return false;
  auto g = [&](u64 o, int n) { u64 r = 0; if (o + n <= v.size()) memcpy(&r, &v[o], n); return r; };
  e.entry = g(24, 8);
  u64 ph = g(32, 8), sh = g(40, 8); int phn = (int)g(56, 2), shn = (int)g(60, 2);
  for (int i = 0; i < phn; i++) { u64 p = ph + i * 56; if (g(p, 4) != 1) continue;
    u64 off = g(p + 8, 8), pa = g(p + 24, 8), fs = g(p + 32, 8);
    if (!fs) continue;
    if (pa < RAM_BASE || pa + fs > RAM_BASE + RAM_SIZE || off + fs > v.size()) return false;
    memcpy(&ram[pa - RAM_BASE], &v[off], fs); }
  for (int i = 0; i < shn; i++) { u64 s = sh + i * 64; if (g(s + 4, 4) != 2) continue;
    u64 off = g(s + 24, 8), sz = g(s + 32, 8), str = g(sh + g(s + 40, 4) * 64 + 24, 8);
    for (u64 k = off; k + 24 <= off + sz && k + 24 <= v.size(); k += 24)
      if (str + g(k, 4) < v.size()) { const char* n = &v[str + g(k, 4)]; u64 a = g(k + 8, 8);
        if (!strcmp(n, "tohost")) e.tohost = a; else if (!strcmp(n, "begin_signature")) e.sigb = a; else if (!strcmp(n, "end_signature")) e.sige = a; } }
  return true;
}
static const char* EV[18] = {"I$ misses", "F3 redirects", "D$ misses", "L1 prefetches", "store forwards", "mispredicts", "order violations", "commit flushes",
  "rename cycles", "rename stalled", "no instructions", "ROB full", "IQ full", "page walk busy", "load at ROB head", "serial vector busy", "L2 misses", "L2 prefetches"};

int main(int argc, char** argv) {
  u64 maxc = 0, from = 0, boot = 0, dtb = 0; string until; vector<std::pair<string, u64>> bins; std::deque<std::pair<string, string>> typed; int lat = 100, harts = NC; bool nopf = false, vund = false, check = true, stats = false; long trace = 0; vector<string> elfs; string sig;
  for (int i = 1; i < argc; i++) { string a = argv[i];
    if (a.rfind("+max=", 0) == 0) maxc = strtoull(&a[5], 0, 0); else if (a.rfind("+lat=", 0) == 0) lat = atoi(&a[5]); else if (a.rfind("+harts=", 0) == 0) harts = atoi(&a[7]);
    else if (a == "+vund") vund = true; else if (a == "+nopf") nopf = true; else if (a == "+nocheck") check = false; else if (a == "+stats") stats = true; else if (a.rfind("+trace=", 0) == 0) trace = atol(&a[7]);
    else if (a.rfind("+from=", 0) == 0) from = strtoull(&a[6], 0, 0); else if (a.rfind("+boot=", 0) == 0) boot = strtoull(&a[6], 0, 0);
    else if (a.rfind("+dtb=", 0) == 0) dtb = strtoull(&a[5], 0, 0); else if (a.rfind("+until=", 0) == 0) until = a.substr(7);
    else if (a.rfind("+load=", 0) == 0) { size_t k = a.rfind('@'); if (k == string::npos) { printf("FAIL %s: no address\n", a.c_str()); return 1; } bins.push_back({a.substr(6, k - 6), strtoull(&a[k + 1], 0, 0)}); }
    else if (a.rfind("+input=", 0) == 0) { size_t k = a.find('|'); string w = k == string::npos ? "" : a.substr(7, k - 7), v = k == string::npos ? a.substr(7) : a.substr(k + 1);
      for (size_t n; (n = v.find("\\n")) != string::npos; ) v.replace(n, 2, "\n"); typed.push_back({w, v}); }
    else if (a.rfind("+sig=", 0) == 0) sig = a.substr(5); else elfs.push_back(a); }
  if (boot) elfs = {"boot"};
  if (!maxc) maxc = boot ? ~0ull : 50000000;
  VerilatedContext ctx; Vcdawg_top t{&ctx}; static Hart H[NC]; static Smp smp; vector<uint8_t> ram(RAM_SIZE + 64); int fails = 0;
  for (auto& fn : elfs) {
    std::fill(ram.begin(), ram.end(), 0); Elf e;
    bool ok = true;
    if (boot) {                              // a boot loader's last instructions, at the top of memory
      for (auto& b : bins) if (!load_bin(b.first, b.second, ram)) { printf("cannot load %s\n", b.first.c_str()); ok = false; }
      static const u32 stub[6] = {0x00000297, 0xf1402573, 0x0182b583, 0x0202b303, 0x00030067, 0x13};      // auipc t0; csrr a0, mhartid; ld a1; ld t1; jr t1
      e.entry = RAM_BASE + RAM_SIZE - 4096; uint8_t* p = &ram[e.entry - RAM_BASE]; memcpy(p, stub, 24); memcpy(p + 24, &dtb, 8); memcpy(p + 32, &boot, 8);
    }
    if (!ok || (!boot && !load_elf(fn.c_str(), ram, e))) { printf("FAIL %s: cannot load\n", fn.c_str()); fails++; continue; }
    for (auto& h : H) { h.iss.reset(e.entry); h.iss.pend.clear(); h.iss.at.v = false; h.iss.bad.clear(); h.inst = h.last = 0; h.cmp = ~0ull; h.resync = false; if (NC > 1) h.iss.g = &smp; else h.iss.ram = ram; }
    if (NC > 1) { smp.mem = ram; smp.past.clear(); }
    struct Rsp { u64 when; int id; u64 line; }; std::deque<Rsp> q; u64 ev[18] = {0}, td[16] = {0}, disp = 0, comm = 0, noiss = 0, bus = 0, rds = 0, wrs = 0, occ = 0, cyc0 = 0, cyc1 = 0, inst0 = 0, inst1 = 0; u32 win = 0;
    u64 mtime = 0, cyc = 0, inst = 0, busy = 0; u32 msip = 0; Plic plic; Uart uart; size_t seen = 0; int res = -1; string why;
    t.nopf = nopf; t.vund = vund; t.rst = 1; t.reset_pc = e.entry; t.meip = t.seip = 0; t.off = ((1u << NC) - 1) & ~((1u << harts) - 1); t.mr_v = 0; t.io_ack = 0; t.m_rdy = 1; t.mtip = t.msip = 0; t.mtime = 0;
    for (int i = 0; i < 4; i++) { t.clk = 0; t.eval(); t.clk = 1; t.eval(); }
    t.rst = 0;
    while (res < 0) {
      // inputs for this cycle
      t.clk = 0;
      { u32 x = 0; for (int h = 0; h < NC; h++) x |= (u32)(mtime >= H[h].cmp) << h; t.mtip = x; } t.msip = msip; plic.src(uart.irq() ? 1u << 10 : 0); if (!uart.irq()) plic.pend &= ~(1u << 10); { u32 x = 0, y = 0; for (int h = 0; h < NC; h++) { x |= (u32)plic.irq(2 * h) << h; y |= (u32)plic.irq(2 * h + 1) << h; } t.meip = x; t.seip = y; } t.mtime = mtime;
      t.m_rdy = cyc >= busy;
      t.mr_v = !q.empty() && q.front().when <= cyc;
      if (t.mr_v) { t.mr_id = q.front().id; u64 a = (q.front().line << 6);
        if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) memcpy(&t.mr_d, &ram[a - RAM_BASE], 64); else memset(&t.mr_d, 0, 64); }
      t.eval();
      if (t.io_v && !t.io_we) { u64 a = t.io_addr, r = 0;
        if (a >= 0x2000000 && a < 0x2010000) { u64 o = a - 0x2000000, full = o < 4 * NC ? (u64)(msip >> (o >> 2) & 1) << 8 * (o & 4) : o >= 0x4000 && o < 0x4000 + 8 * NC ? H[(o - 0x4000) >> 3].cmp : (o & ~7ull) == 0xbff8 ? mtime : 0; r = full >> 8 * (a & 7); }
        else if (a >= 0x10000000 && a < 0x10000008) r = uart.read(a & 7);
        else if (a >= 0xc000000 && a < 0x10000000) r = plic.read((u32)(a - 0xc000000));
        else if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) memcpy(&r, &ram[a - RAM_BASE], 8);      // page marked uncached
        t.io_rd = r; }
      t.io_ack = t.io_v; t.eval();
      // observe
      if (t.m_v && t.m_rdy) { u64 a = (u64)t.m_line << 6; busy = cyc + 2; if (win != 2) t.m_we ? wrs++ : rds++;
        if (t.m_we) { if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) memcpy(&ram[a - RAM_BASE], &t.m_wd, 64); }
        else q.push_back({cyc + lat, (int)t.m_id, t.m_line}); }
      if (t.mr_v && t.mr_rdy) q.pop_front();
      if (t.io_v && t.io_we) { u64 a = t.io_addr, d = t.io_wd;
        if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) { memcpy(&ram[a - RAM_BASE], &d, 1 << t.io_size);
          if (NC > 1) { auto& p = H[t.io_hart].iss.pend; if (!p.empty() && p.front().pa[0] == a) p.pop_front(); for (int k = 0; k < 1 << t.io_size; k++) smp.write(a + k, (uint8_t)(d >> 8 * k)); } }
        else if (a >= 0x10000000 && a < 0x10000008) { uart.write(a & 7, (u32)d); if (a == 0x10000007 && !boot) win = (u32)d; }   // scratch register: 1 starts the measured part, 2 ends it
        else if (a >= 0xc000000 && a < 0x10000000) plic.write((u32)(a - 0xc000000), (u32)d);
        else if (a >= 0x2000000 && a < 0x2000000 + 4 * NC) { int h = (int)(a >> 2 & (NC - 1)); msip = (msip & ~(1u << h)) | (u32)(d & 1) << h; }
        else if (a >= 0x2004000 && a < 0x2004000 + 8 * NC) { u64& mtimecmp = H[(a - 0x2004000) >> 3].cmp; int s = 8 * (a & 7), n = 8 << t.io_size; u64 m = n == 64 ? ~0ull : ((1ull << n) - 1) << s; mtimecmp = (mtimecmp & ~m) | (d << s & m); }
        else if (a >= 0x200bff8 && a < 0x200c000) { int s = 8 * (a & 7), n = 8 << t.io_size; u64 m = n == 64 ? ~0ull : ((1ull << n) - 1) << s; mtime = (mtime & ~m) | (d << s & m); } }
      if (NC == 1 && t.tr_vst && check) H[0].iss.wr(el(t.tr_vsa, 0, 64), el(t.tr_vsd, 0, 64), 1 << t.tr_vss);
      if (NC > 1) { smp.tick(cyc);            // the data caches as they are written: each store must be the oldest one its core has waiting
        for (int h = 0; h < NC; h++) { Iss& m = H[h].iss; auto lose = [&](u64 pa) { for (int j = 0; j < NC; j++) if (j != h && H[j].iss.raddr == pa >> 3) H[j].iss.rlost = true; };
          if (el(t.mw_pv, h, 1)) { u64 a = el(t.mw_pa, h, 64), d = el(t.mw_pd, h, 64); lose(a); for (int k = 0; k < 8; k++) smp.write(a + k, (uint8_t)(d >> 8 * k)); }
          if (!el(t.mw_v, h, 1)) continue;
          u64 a = el(t.mw_a, h, 64), l2 = el(t.mw_l2, h, 64); u32 bm = (u32)el(t.mw_bm, h, 16); Store s;
          if (el(t.mw_ns, h, 1)) {
            Atom& q = m.at; q = Atom{true, (bool)el(t.mw_z, h, 1), a, 0, el(t.mw_d, 2 * h, 64), __builtin_popcount(bm)};
            if (q.z) { q.pa = a & ~63ull; for (int k = 0; k < 64; k++) smp.write(q.pa + k, 0); for (int k = 0; k < 64; k += 8) lose(q.pa + k); }
            else { memcpy(&q.old, &smp.mem[a - RAM_BASE], q.n); for (int k = 0; k < q.n; k++) smp.write(a + k, (uint8_t)(q.neu >> 8 * k)); lose(a); }
          } else {
            for (int k = 0; k < 16; k++) if (bm >> k & 1) { u64 o = (a & 63) + k; s.add(o < 64 ? a + k : l2 + o - 64, (uint8_t)el(t.mw_d, 16 * h + k, 8)); }
            size_t two = 1 + el(t.mw_two, h, 1); if (two == 2 && m.pend.size() > 1) { m.pend[1] = m.pend[0].with(m.pend[1]); m.pend.pop_front(); two = 1; }
            if (check && res < 0 && (m.pend.size() < two || !(m.pend.front() == s))) { char b[300]; bool z = m.pend.empty();
              snprintf(b, sizeof b, "hart %d writes the cache at cycle %llu: %d bytes at %llx; its oldest waiting store: %d bytes at %llx, %s", h, cyc, s.n, s.pa[0],
                z ? 0 : m.pend.front().n, z ? 0 : m.pend.front().pa[0], !z && m.pend.front().n == s.n && !memcmp(m.pend.front().pa, s.pa, 8 * s.n) ? "other data" : "another place"); why = b; res = 2; }
            if (!m.pend.empty()) m.pend.pop_front();
            for (int k = 0; k < s.n; k++) { smp.write(s.pa[k], s.b[k]); lose(s.pa[k]); } } } }
      auto host = [&](u64 d, bool dw) {        // a store to tohost prints a character or ends the program
        if ((u32)d && dw && d >> 48 == 0x0101) putchar((int)(d & 255));
        else if (d & 1) { res = (u32)d == 1 ? 0 : 1; if (res) why = "tohost = " + std::to_string((u32)d); } };
      if (e.tohost && t.io_v && t.io_we && t.io_addr == e.tohost) host(t.io_wd, t.io_size == 3);
      for (int h = 0; h < NC; h++) if (e.tohost && el(t.mw_v, h, 1) && !el(t.mw_ns, h, 1)) {      // maybe written together with its neighbour
        u64 at = e.tohost - el(t.mw_a, h, 64), d = 0; u32 bm = at < 16 ? (u32)el(t.mw_bm, h, 16) >> at & 255 : 0;
        for (int k = 0; k < 8; k++) if (bm >> k & 1) d |= el(t.mw_d, 16 * h + (int)at + k, 8) << 8 * k;
        if (bm & 1) host(d, bm == 255); }
      if (win == 1) { memset(ev, 0, sizeof ev); memset(td, 0, sizeof td); noiss = 0; disp = comm = bus = rds = wrs = occ = 0; cyc0 = cyc; inst0 = inst; win = 0; }
      if (win != 2) { cyc1 = cyc + 1; inst1 = inst;
      for (int k = 0; k < 18; k++) ev[k] += el(t.ev, k < 16 ? k : 16 * (NC - 1) + k, 1);       // of core 0 and the L2
      occ += q.size(); bus += cyc < busy; disp += t.td_n & 15; comm += t.td_c & 15; noiss += t.td_el & 15; td[t.td_why & 15] += DW - (t.td_n & 15); }
      for (int h = 0; h < NC; h++) { Iss& iss = H[h].iss; const int CW_ = DW, z = h * CW_;          // all sizes commit as many as they decode
      if (!el(t.tr_v, h, CW_) && !el(t.tr_vs, h, CW_) && !el(t.tr_trap, h, 1)) { if (cyc - H[h].last > 20000 && h < harts && res < 0) { res = 3; why = "hart " + std::to_string(h) + ": no commit for 20000 cycles at cycle " + std::to_string(cyc) + ", inst " + std::to_string(H[h].inst); } continue; }
      for (int k = 0; k < CW_; k++) {
        if (el(t.tr_vs, z + k, 1) && check) {                  // a piece of a fast vector store reaches the model's memory in program order
          u64 a = el(t.tr_vsl, z + k, 64), l = el(t.tr_vsp, z + k, 64); u32 m = (u32)el(t.tr_vsm, z + k, 16); Store s;
          for (int j = 0; j < 16; j++) if (m >> j & 1) { u64 p = (a & 63) + j < 64 ? a + j : l + (a & 63) + j - 64; uint8_t b = (uint8_t)el(t.tr_vsq, 16 * (z + k) + j, 8); if (NC > 1) s.add(p, b); else iss.wr(p, b, 1); }
          if (s.n) iss.pend.push_back(s);
        }
        if (!el(t.tr_v, z + k, 1)) continue;
        u64 pc = el(t.tr_pc, z + k, 64), wd = el(t.tr_wd, z + k, 64);
        u32 in = (u32)el(t.tr_instr, z + k, 32); int rdn = (int)el(t.tr_rd, z + k, 6); bool rdv = el(t.tr_rdv, z + k, 1);
        inst++; H[h].inst++; H[h].last = cyc;
        if (trace > 0 && cyc >= from) { trace--; if (NC > 1) fprintf(stderr, "%d ", h); fprintf(stderr, "%8llu %016llx %08x x%-2d %016llx\n", cyc, pc, in, rdv ? rdn : 0, rdv ? wd : 0); }
        if (check && res < 0) {
          iss.satp = el(t.tr_satp, h, 64); iss.prv = (int)el(t.tr_prv, h, 2); iss.dprv = (int)el(t.tr_dprv, h, 2); iss.vsatp = el(t.tr_vsatp, h, 64); iss.hgatp = el(t.tr_hgatp, h, 64);
          iss.virt = el(t.tr_virt, h, 1); iss.dvirt = el(t.tr_dvirt, h, 1); iss.dpmm = (int)el(t.tr_dpmm, h, 2);
          if (H[h].resync) { iss.pc = pc; H[h].resync = false; }
          u64 ep = iss.pc, old[64]; memcpy(old, iss.x, sizeof old); auto o = iss.step(wd);
          // compressed HINTs may be expanded to a nop: not writing is the same as writing the old value
          bool rvc = (iss.fetch16(ep) & 3) != 3; if (rvc && o.rd && !rdv && o.val == old[o.rd]) o.rd = 0;
          if (in == 0x30200073 || in == 0x10200073) H[h].resync = true;
          char buf[400];
          if (ep != pc || (!rvc && o.instr != in) || (o.rd ? !rdv || o.rd != rdn || o.val != wd : rdv)) {
            snprintf(buf, sizeof buf, "mismatch at cycle %llu inst %llu hart %d\n   core  pc=%016llx %08x x%d=%016llx (%d)\n   model pc=%016llx %08x x%d=%016llx", cyc, H[h].inst, h, pc, in, rdn, wd, rdv, ep, o.instr, o.rd, o.val);
            why = buf; res = 2; }
          else if (!iss.bad.empty()) { snprintf(buf, sizeof buf, "hart %d, cycle %llu, pc %llx: %s", h, cyc, pc, iss.bad.c_str()); why = buf; res = 2; } } }
      if (el(t.tr_trap, h, 1)) { H[h].last = cyc; H[h].resync = true;       // a reservation outlives the trap, as MRET and SRET allow; only a handler's own SC ends it
        if (trace > 0 && cyc >= from) fprintf(stderr, "hart %d %8llu trap int=%d cause=%d tval=%llx\n", h, cyc, (int)el(t.tr_int, h, 1), (int)el(t.tr_cause, h, 5), el(t.tr_tval, h, 64)); } }
      if (uart.out.size() != seen) {          // the console printed something: is it what we wait for?
        seen = uart.out.size(); size_t k;
        if (!typed.empty() && (k = uart.out.find(typed.front().first)) != string::npos) { for (char c : typed.front().second) uart.rx.push_back(c); uart.out.clear(); seen = 0; typed.pop_front(); }
        else if (typed.empty() && !until.empty() && uart.out.find(until) != string::npos) { if (res < 0) res = 0; }
        if (uart.out.size() > 8192) { uart.out.erase(0, 4096); seen = uart.out.size(); } }
      if (boot && cyc % 20000000 == 0 && cyc) fprintf(stderr, "[%llu million cycles, %llu million instructions, privilege %d]\n", cyc / 1000000, inst / 1000000, (int)el(t.tr_prv, 0, 2));
      if (res < 0 && cyc > maxc) { res = 4; why = "cycle limit"; }
      t.clk = 1; t.eval(); cyc++; mtime++;
    }
    if (!sig.empty()) { std::ofstream f(sig); char b[20]; for (u64 a = e.sigb; a < e.sige; a += 8) { snprintf(b, sizeof b, "%016llx\n", H[0].iss.rd(a, 8)); f << b; } }
    if (res) { fails++; printf("FAIL %s: %s\n", fn.c_str(), why.c_str()); } else printf("PASS %s cycles=%llu inst=%llu ipc=%.3f\n", fn.c_str(), cyc, inst, (double)inst / cyc);
    if (NC > 1 && harts > 1) { printf("  instructions of each core:"); for (auto& h : H) printf(" %llu", h.inst); printf("\n"); }
    if (stats) for (int k = 0; k < 18; k++) if (*EV[k]) printf("  %-18s %10llu\n", EV[k], ev[k]);
    if (stats) {                             // where every dispatch slot went; the shares add up to 100%.  A piece of a vector instruction takes a slot
      static const char* W[15] = {"", "squash recovery", "I-cache/I-TLB", "fetch bandwidth", "ROB groups", "integer scheduler", "memory scheduler",
        "store-data scheduler", "FP/vector scheduler", "load queue", "store queue", "scalar registers", "vector registers", "branch checkpoints", "ROB register log"};
      u64 wc = cyc1 - cyc0, wi = inst1 - inst0; double n = (double)DW * wc; printf("  -- dispatch slots, %% of %llu cycles x %d\n  %-22s %6.1f\n  %-22s %6.1f\n", wc, DW, "committed", 100 * comm / n, "wrong path", 100 * (double)(s64)(disp - comm) / n);
      for (int k = 1; k < 15; k++) printf("  %-22s %6.1f\n", W[k], 100 * td[k] / n);
      printf("  -- finished at rename, never issued: %.1f%% of committed instructions\n", wi ? 100.0 * noiss / wi : 0.0);
      // What limits the program.  Retiring over 60% of the slots counts as busy; otherwise the largest loss decides, and a full
      // window or scheduler is explained by what the oldest instruction and the memory bus were doing.
      auto P = [&](u64 x) { return 100.0 * x / wc; }; double front = 100 * (td[2] + td[3]) / n, spec = 100 * (td[1] + (double)(s64)(disp - comm)) / n, back = 0, ret = 100 * comm / n;
      for (int k = 4; k < 15; k++) back += 100 * td[k] / n;
      double line = 64.0 * (rds + wrs) / wc, lat_ = rds ? (double)occ / rds : 0;
      printf("  -- memory: %.1f bytes/cycle, bus busy %.1f%%, %.1f reads in flight, %.0f cycles each; load at ROB head %.1f%%, page walk %.1f%%, serial vector %.1f%% of cycles\n",
        line, P(bus), (double)occ / wc, lat_, P(ev[14]), P(ev[13]), P(ev[15]));
      const char* c = ret > 60 ? "nothing much: busy" : front > spec && front > back ? (td[2] > td[3] ? "instruction cache" : "fetch bandwidth") : spec > back ? "branch prediction"
        : P(ev[15]) > 30 ? "serial vector engine" : P(bus) > 80 ? "memory bandwidth" : P(ev[13]) > 50 ? "address translation" : P(ev[14]) > 40 && rds * 100 > wc / 10 ? "memory latency"
        : "dependencies or execution units";
      printf("  limited by  %s (front end %.0f%%, speculation %.0f%%, back end %.0f%% of slots)\n", c, front, spec, back); }
    fflush(stdout);
  }
  t.final();
  return fails ? 1 : 0;
}
