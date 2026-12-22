// main.cpp - Verilator harness for the CDAWG core: memory with latency, devices, lock-step checking
// +vund: vector elements that may be filled with ones keep their value instead, as in Sail
// usage: Vcdawg_top [+max=N] [+lat=N] [+nocheck] [+stats] [+trace=N] [+sig=file] elf...
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#include "Vcdawg_top.h"
#include "verilated.h"
#include "iss.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <iterator>
#include <string>
using std::string; using std::vector;

// interrupt controller with the SiFive register layout, and the UART's transmit interrupt as source 10
struct Plic {
  u32 pri[32] = {0}, pend = 0, en[2] = {0}, th[2] = {0}, busy = 0;
  void src(u32 lines) { pend |= lines & ~busy; }
  int best(int c) const { int b = 0; for (int i = 1; i < 32; i++) if ((pend & en[c]) >> i & 1 && pri[i] > (b ? pri[b] : 0)) b = i; return b; }
  bool irq(int c) const { int b = best(c); return b && pri[b] > th[c]; }
  u32 read(u32 o) {
    if (o < 128) return pri[o / 4]; if (o == 0x1000) return pend;
    if (o == 0x2000 || o == 0x2080) return en[o >> 7 & 1];
    if (o == 0x200000 || o == 0x201000) return th[o >> 12 & 1];
    if (o == 0x200004 || o == 0x201004) { int b = best(o >> 12 & 1); if (b) { pend &= ~(1u << b); busy |= 1u << b; } return b; }
    return 0; }
  void write(u32 o, u32 v) {
    if (o >= 4 && o < 128) pri[o / 4] = v & 7; else if (o == 0x2000 || o == 0x2080) en[o >> 7 & 1] = v & ~1u;
    else if (o == 0x200000 || o == 0x201000) th[o >> 12 & 1] = v & 7;
    else if (o == 0x200004 || o == 0x201004) busy &= ~(1u << (v & 31)); }
};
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
  u64 maxc = 50000000; int lat = 100; bool nopf = false, vund = false, check = true, stats = false; long trace = 0; vector<string> elfs; string sig;
  for (int i = 1; i < argc; i++) { string a = argv[i];
    if (a.rfind("+max=", 0) == 0) maxc = strtoull(&a[5], 0, 0); else if (a.rfind("+lat=", 0) == 0) lat = atoi(&a[5]);
    else if (a == "+vund") vund = true; else if (a == "+nopf") nopf = true; else if (a == "+nocheck") check = false; else if (a == "+stats") stats = true; else if (a.rfind("+trace=", 0) == 0) trace = atol(&a[7]);
    else if (a.rfind("+sig=", 0) == 0) sig = a.substr(5); else elfs.push_back(a); }
  VerilatedContext ctx; Vcdawg_top t{&ctx}; Iss iss; vector<uint8_t> ram(RAM_SIZE + 64); int fails = 0;
  for (auto& fn : elfs) {
    std::fill(ram.begin(), ram.end(), 0); Elf e;
    if (!load_elf(fn.c_str(), ram, e)) { printf("FAIL %s: cannot load\n", fn.c_str()); fails++; continue; }
    iss.ram = ram; iss.reset(e.entry);
    struct Rsp { u64 when; int id; u64 line; }; std::deque<Rsp> q; u64 ev[18] = {0}, td[12] = {0}, disp = 0, bus = 0, rds = 0, wrs = 0, occ = 0, cyc0 = 0, cyc1 = 0, inst0 = 0, inst1 = 0; u32 win = 0;
    u64 mtime = 0, mtimecmp = ~0ull, cyc = 0, inst = 0, last = 0, busy = 0; u32 msip = 0, ier = 0; Plic plic; bool resync = false; int res = -1; string why;
    t.nopf = nopf; t.vund = vund; t.rst = 1; t.reset_pc = e.entry; t.meip = t.seip = 0; t.mr_v = 0; t.io_ack = 0; t.m_rdy = 1; t.mtip = t.msip = 0; t.mtime = 0;
    for (int i = 0; i < 4; i++) { t.clk = 0; t.eval(); t.clk = 1; t.eval(); }
    t.rst = 0;
    while (res < 0) {
      // inputs for this cycle
      t.clk = 0;
      t.mtip = mtime >= mtimecmp; t.msip = msip & 1; plic.src(ier & 2 ? 1u << 10 : 0); if (!(ier & 2)) plic.pend &= ~(1u << 10); t.meip = plic.irq(0); t.seip = plic.irq(1); t.mtime = mtime;
      t.m_rdy = cyc >= busy;
      t.mr_v = !q.empty() && q.front().when <= cyc;
      if (t.mr_v) { t.mr_id = q.front().id; u64 a = (q.front().line << 6);
        if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) memcpy(&t.mr_d, &ram[a - RAM_BASE], 64); else memset(&t.mr_d, 0, 64); }
      t.eval();
      if (t.io_v && !t.io_we) { u64 a = t.io_addr, r = 0;
        if (a >= 0x2000000 && a < 0x2010000) { u64 o = a - 0x2000000, full = o < 4 ? msip : (o & ~7ull) == 0x4000 ? mtimecmp : (o & ~7ull) == 0xbff8 ? mtime : 0; r = full >> 8 * (a & 7); }
        else if (a == 0x10000005) r = 0x60; else if (a == 0x10000001) r = ier; else if (a == 0x10000002) r = ier & 2 ? 2 : 1;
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
        if (a >= RAM_BASE && a < RAM_BASE + RAM_SIZE) memcpy(&ram[a - RAM_BASE], &d, 1 << t.io_size);
        else if (a == 0x10000000) { putchar((int)(d & 255)); }
        else if (a == 0x10000001) ier = (u32)d & 15; else if (a >= 0xc000000 && a < 0x10000000) plic.write((u32)(a - 0xc000000), (u32)d);
        else if (a == 0x10000007) win = (u32)d;          // UART scratch register: 1 starts the measured part, 2 ends it
        else if (a == 0x2000000) msip = (u32)d;
        else if (a >= 0x2004000 && a < 0x2004008) { int s = 8 * (a & 7), n = 8 << t.io_size; u64 m = n == 64 ? ~0ull : ((1ull << n) - 1) << s; mtimecmp = (mtimecmp & ~m) | (d << s & m); }
        else if (a >= 0x200bff8 && a < 0x200c000) { int s = 8 * (a & 7), n = 8 << t.io_size; u64 m = n == 64 ? ~0ull : ((1ull << n) - 1) << s; mtime = (mtime & ~m) | (d << s & m); } }
      if (t.tr_vst && check) iss.wr(t.tr_vsa, t.tr_vsd, 1 << t.tr_vss);
      if (t.st_v && e.tohost && t.st_addr == e.tohost && (t.st_data & 0xffffffff)) {
        u64 d = t.st_data;
        if (t.st_size == 3 && d >> 48 == 0x0101) putchar((int)(d & 255));
        else if (d & 1) { res = (d & 0xffffffff) == 1 ? 0 : 1; if (res) why = "tohost = " + std::to_string(d & 0xffffffff); } }
      if (win == 1) { memset(ev, 0, sizeof ev); memset(td, 0, sizeof td); disp = bus = rds = wrs = occ = 0; cyc0 = cyc; inst0 = inst; win = 0; }
      if (win != 2) { cyc1 = cyc + 1; inst1 = inst;
      for (int k = 0; k < 18; k++) ev[k] += t.ev >> k & 1;
      occ += q.size(); bus += cyc < busy; disp += t.td_n; td[t.td_why] += DW - t.td_n; }
      for (int k = 0; k < 8; k++) {
        if (t.tr_vs >> k & 1 && check) {                       // a piece of a fast vector store reaches the model's memory in program order
          u64 a, l; uint8_t d[16]; u32 m = ((uint16_t*)&t.tr_vsm)[k];
          memcpy(&a, (u32*)&t.tr_vsl + 2 * k, 8); memcpy(&l, (u32*)&t.tr_vsp + 2 * k, 8); memcpy(d, (u32*)&t.tr_vsq + 4 * k, 16);
          for (int j = 0; j < 16; j++) if (m >> j & 1) iss.wr((a & 63) + j < 64 ? a + j : l + (a & 63) + j - 64, d[j], 1);
        }
        if (!(t.tr_v >> k & 1)) continue;
        u64 pc, wd; memcpy(&pc, (u32*)&t.tr_pc + 2 * k, 8); memcpy(&wd, (u32*)&t.tr_wd + 2 * k, 8);
        u32 in = ((u32*)&t.tr_instr)[k]; int rdn = (int)((u64)t.tr_rd >> 6 * k & 63); bool rdv = t.tr_rdv >> k & 1;
        inst++; last = cyc;
        if (trace > 0) { trace--; fprintf(stderr, "%8llu %016llx %08x x%-2d %016llx\n", cyc, pc, in, rdv ? rdn : 0, rdv ? wd : 0); }
        if (check && res < 0) {
          iss.satp = t.tr_satp; iss.prv = t.tr_prv; iss.dprv = t.tr_dprv; iss.vsatp = t.tr_vsatp; iss.hgatp = t.tr_hgatp; iss.virt = t.tr_virt; iss.dvirt = t.tr_dvirt; iss.dpmm = t.tr_dpmm;
          if (resync) { iss.pc = pc; resync = false; }
          u64 ep = iss.pc, old[64]; memcpy(old, iss.x, sizeof old); auto o = iss.step(wd);
          // compressed HINTs may be expanded to a nop: not writing is the same as writing the old value
          bool rvc = (iss.fetch16(ep) & 3) != 3; if (rvc && o.rd && !rdv && o.val == old[o.rd]) o.rd = 0;
          if (in == 0x30200073 || in == 0x10200073) resync = true;
          char buf[400];
          if (ep != pc || (!rvc && o.instr != in) || (o.rd ? !rdv || o.rd != rdn || o.val != wd : rdv)) {
            snprintf(buf, sizeof buf, "mismatch at cycle %llu inst %llu\n   core  pc=%016llx %08x x%d=%016llx (%d)\n   model pc=%016llx %08x x%d=%016llx", cyc, inst, pc, in, rdn, wd, rdv, ep, o.instr, o.rd, o.val);
            why = buf; res = 2; } } }
      if (t.tr_trap) { last = cyc; resync = true; iss.resv = false;
        if (trace > 0) fprintf(stderr, "%8llu trap int=%d cause=%d tval=%llx\n", cyc, t.tr_int, t.tr_cause, (u64)t.tr_tval); }
      if (res < 0 && cyc - last > 20000) { res = 3; why = "no commit for 20000 cycles at cycle " + std::to_string(cyc) + ", inst " + std::to_string(inst); }
      if (res < 0 && cyc > maxc) { res = 4; why = "cycle limit"; }
      t.clk = 1; t.eval(); cyc++; mtime++;
    }
    if (!sig.empty()) { std::ofstream f(sig); char b[20]; for (u64 a = e.sigb; a < e.sige; a += 8) { snprintf(b, sizeof b, "%016llx\n", iss.rd(a, 8)); f << b; } }
    if (res) { fails++; printf("FAIL %s: %s\n", fn.c_str(), why.c_str()); } else printf("PASS %s cycles=%llu inst=%llu ipc=%.3f\n", fn.c_str(), cyc, inst, (double)inst / cyc);
    if (stats) for (int k = 0; k < 18; k++) if (*EV[k]) printf("  %-18s %10llu\n", EV[k], ev[k]);
    if (stats) {                             // where every dispatch slot went; the shares add up to 100%
      static const char* W[12] = {"", "squash recovery", "I-cache/I-TLB", "fetch bandwidth", "ROB full", "integer scheduler", "memory scheduler",
        "store-data scheduler", "FP scheduler", "load queue", "store queue", "registers/checkpoints"};
      u64 wc = cyc1 - cyc0, wi = inst1 - inst0; double n = (double)DW * wc; printf("  -- dispatch slots, %% of %llu cycles x %d\n  %-22s %6.1f\n  %-22s %6.1f\n", wc, DW, "committed", 100 * wi / n, "wrong path", 100 * (double)(s64)(disp - wi) / n);
      for (int k = 1; k < 12; k++) printf("  %-22s %6.1f\n", W[k], 100 * td[k] / n);
      // What limits the program.  Retiring over 60% of the slots counts as busy; otherwise the largest loss decides, and a full
      // window or scheduler is explained by what the oldest instruction and the memory bus were doing.
      auto P = [&](u64 x) { return 100.0 * x / wc; }; double front = 100 * (td[2] + td[3]) / n, spec = 100 * (td[1] + (double)(s64)(disp - wi)) / n, back = 0, ret = 100 * wi / n;
      for (int k = 4; k < 12; k++) back += 100 * td[k] / n;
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
