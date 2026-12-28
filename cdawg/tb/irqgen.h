// irqgen.h - interrupts at random moments, for programs that know nothing of them (+irq, see run_irq.sh)
// Each core has four lines: software, timer and external for M, external for S.  A line rises after a random time or, half the time, a few
// cycles after the next thing of a certain kind that happens in the core, because the windows in which an interrupt can do harm are a
// cycle or two long and belong to such things.  It falls when the interrupt is taken, or some time later, so that it is taken again at
// once; and now and then after a few cycles, taken or not.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <cstdint>
struct IrqGen {
  // what a line can wait for
  enum Ev { DEVICE, DMISS, IMISS, MISPREDICT, ORDER, FLUSH, WALK, HEADLOAD, SERIAL, SYSTEM, TRAP, ATOMIC, VECTOR, STORE, STALL, NEV };
  struct Line { bool up = false; int ev = -1; uint32_t late = 0; uint64_t at = 0, off = 0; } l[4];
  uint64_t r = 1, turn = 0; uint32_t mask = 0; int pace = 1;
  uint32_t rnd(uint32_t n) { r ^= r << 13; r ^= r >> 7; r ^= r << 17; return (uint32_t)((r >> 20) % n); }
  void start(uint64_t seed, uint32_t lines) {
    *this = IrqGen(); r = seed * 0x9e3779b97f4a7c15ull | 1; mask = lines;
    for (int k = 0; k < 8; k++) rnd(2); for (int k = 0; k < 4; k++) next(k, 0); }
  void next(int k, uint64_t cyc) {
    static const uint32_t mean[4] = {50, 400, 400, 3000};      // the pace changes every few thousand cycles
    Line& x = l[k]; x.up = false; x.at = cyc + 1 + rnd(2 * mean[pace] * (k == 2 ? 3 : 1));      // the external interrupt has the long handler
    x.ev = rnd(2) ? (int)rnd(NEV) : -1; x.late = rnd(4) ? rnd(8) : rnd(50); }
  // the lines in this cycle, a bit each.  ev: what happened in the last one
  uint32_t tick(uint64_t cyc, uint32_t ev) {
    uint32_t up = 0;
    if (cyc >= turn) { pace = (int)rnd(4); turn = cyc + 500 + rnd(10000); }
    for (int k = 0; k < 4; k++) if (mask >> k & 1) { Line& x = l[k];
      if (x.up) { if (cyc >= x.off) next(k, cyc); }
      else if (cyc >= x.at) {
        if (x.ev >= 0 && ev >> x.ev & 1) { x.ev = -1; x.at = cyc + x.late; }
        else if (x.ev >= 0 && cyc > x.at + 3000) x.ev = -1;           // it does not happen in this program
        if (x.ev < 0 && cyc >= x.at) { x.up = true; x.off = cyc + (rnd(8) ? 3000 : 1 + rnd(12)); } }
      up |= (uint32_t)x.up << k; }
    return up; }
  void took(int k, uint64_t cyc) { if (l[k].up) l[k].off = cyc + 1 + (rnd(4) ? 0 : rnd(150)); }
};
