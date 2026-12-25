# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2; the cycles are rewritten whenever a change is meant to move them, last on 2026-12-25. Every figure here is measured in simulation
unless it is marked otherwise.

| Check | Result | Compared by |
|---|---|---|
| Architecture tests, big core | 4,591 of 4,591 pass in 90 suites ([list](baseline_suites.txt)) | `make -C cdawg regress` |
| Lint, the three cores, one and four of them, and builds of two and three sizes | 3 known messages ([list](lint_known.txt)) | `make -C cdawg lint` |
| Cycles and instructions | below ([list](baseline_cycles.txt)) | `make -C cdawg cycles` |
| Area, timing, power | unavailable: no synthesis library or power tool is installed ([EDA.md](../EDA.md)) | - |

## Cycles

Whole programs, start-up included, so the numbers are higher than those in [SPEC.md](../SPEC.md), which count only the timed part.
The memory model has a fixed latency of 100 cycles. Instruction counts differ slightly between the cores where a program prints its own cycle count.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, mid | IPC, mid | Cycles, small | IPC, small |
|---|---|---|---|---|---|---|---|
| ai_decode | 255,517 | 354,489 | 0.72 | 372,232 | 0.69 | 366,159 | 0.70 |
| ai_fp16 | 18,902 | 14,956 | 1.26 | 22,139 | 0.86 | 26,031 | 0.73 |
| ai_fp32_blocked | 148,500 | 62,382 | 2.38 | 94,991 | 1.56 | 101,894 | 1.46 |
| coremark | 477,427 | 169,657 | 2.81 | 195,874 | 2.44 | 232,469 | 2.05 |
| interpreter | 393,111 | 323,361 | 1.22 | 340,559 | 1.15 | 365,529 | 1.08 |
| matrix | 151,727 | 38,703 | 3.92 | 55,102 | 2.75 | 68,047 | 2.23 |
| mem_chain | 410,029 | 2,465,991 | 0.17 | 2,460,171 | 0.17 | 2,461,744 | 0.17 |
| mem_pages | 127,497 | 152,192 | 0.84 | 212,603 | 0.60 | 348,140 | 0.37 |
| mem_random | 98,727 | 56,486 | 1.75 | 68,115 | 1.45 | 139,124 | 0.71 |
| mem_stride | 65,976 | 59,125 | 1.12 | 66,698 | 0.99 | 128,686 | 0.51 |
| mem_triad | 1,180,073 | 430,857 | 2.74 | 415,776 | 2.84 | 425,878 | 2.77 |
| sieve | 316,894 | 100,891 | 3.14 | 105,372 | 3.01 | 129,842 | 2.44 |
| sort | 291,154 | 203,970 | 1.43 | 210,473 | 1.38 | 225,905 | 1.29 |
| string_scan | 545,267 | 300,632 | 1.81 | 346,172 | 1.58 | 385,019 | 1.42 |
| tree_search | 207,008 | 242,971 | 0.85 | 251,623 | 0.82 | 247,430 | 0.84 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
