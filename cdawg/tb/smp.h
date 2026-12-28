// smp.h - the memory that the checking models of several cores share
// It changes when a data cache is written, which is the moment every core can see a store.  Each model keeps its own committed stores
// until then.  A load may have read a value that another core has replaced since, but only a moment ago: a core that loses a line runs
// its early loads again.  So the last writes are remembered for WINDOW cycles, and an older value than that is an error.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#pragma once
#include <cstdint>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <vector>
struct Smp {
  static const uint64_t BASE = 0x80000000ull, SIZE = 128ull << 20, WINDOW = 64;
  struct Old { uint64_t cyc, pa; uint8_t b; };
  std::vector<uint8_t> mem; std::deque<Old> past; uint64_t now = 0;
  void write(uint64_t pa, uint8_t b) { if (pa - BASE < SIZE) { past.push_back({now, pa, mem[pa - BASE]}); mem[pa - BASE] = b; } }
  void tick(uint64_t cyc) { now = cyc; while (!past.empty() && past.front().cyc + WINDOW < now) past.pop_front(); }
  bool was(uint64_t pa, uint8_t b) const {
    if (pa - BASE >= SIZE || mem[pa - BASE] == b) return true;
    for (auto& o : past) if (o.pa == pa && o.b == b) return true;
    return false; }
};
// one store on its way from commit to the cache, byte by byte, as it may cross a page
struct Store { int n = 0; uint64_t pa[16]; uint8_t b[16];
  void add(uint64_t p, uint8_t v) { if (n < 16) { pa[n] = p; b[n++] = v; } }
  bool operator==(const Store& o) const { return n == o.n && !memcmp(pa, o.pa, 8 * n) && !memcmp(b, o.b, n); }
  // with the next store, when both are written at once: in the order of the addresses, and empty if that is more than 16 bytes
  Store with(const Store& y) const { std::map<uint64_t, uint8_t> m; Store r; for (int k = 0; k < n; k++) m[pa[k]] = b[k]; for (int k = 0; k < y.n; k++) m[y.pa[k]] = y.b[k];
    if (m.size() <= 16) for (auto& e : m) r.add(e.first, e.second); return r; } };
// what the instruction at the head of the reorder buffer did to memory: an atomic or SC reads and writes at once
struct Atom { bool v = false, z = false; uint64_t pa = 0, old = 0, neu = 0; int n = 0; };
