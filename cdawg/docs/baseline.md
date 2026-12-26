# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2; the cycles are rewritten whenever a change is meant to move them, last on 2026-12-25 for the changes under "Wider, and what was built instead" in SPEC.md. Every figure here is measured in simulation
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
| ai_decode | 255,485 | 243,970 | 1.05 | 257,496 | 0.99 | 278,041 | 0.92 |
| ai_fp16 | 18,902 | 13,411 | 1.41 | 21,129 | 0.90 | 25,719 | 0.74 |
| ai_fp32_blocked | 148,476 | 47,911 | 3.10 | 80,456 | 1.85 | 92,445 | 1.61 |
| coremark | 477,421 | 165,385 | 2.89 | 195,753 | 2.44 | 232,061 | 2.06 |
| interpreter | 393,111 | 319,727 | 1.23 | 340,554 | 1.15 | 365,378 | 1.08 |
| matrix | 151,716 | 28,550 | 5.31 | 39,528 | 3.84 | 52,552 | 2.89 |
| mem_chain | 409,749 | 2,250,730 | 0.18 | 2,244,402 | 0.18 | 2,275,656 | 0.18 |
| mem_pages | 127,211 | 146,283 | 0.87 | 206,194 | 0.62 | 343,632 | 0.37 |
| mem_random | 98,437 | 56,351 | 1.75 | 64,687 | 1.52 | 130,148 | 0.76 |
| mem_stride | 65,686 | 58,569 | 1.12 | 58,437 | 1.12 | 113,007 | 0.58 |
| mem_triad | 1,179,787 | 269,173 | 4.38 | 349,883 | 3.37 | 439,534 | 2.68 |
| sieve | 316,878 | 94,678 | 3.35 | 103,710 | 3.06 | 129,817 | 2.44 |
| sort | 291,145 | 199,226 | 1.46 | 210,459 | 1.38 | 225,666 | 1.29 |
| string_scan | 545,267 | 270,454 | 2.02 | 346,172 | 1.58 | 384,979 | 1.42 |
| tree_search | 207,008 | 241,078 | 0.86 | 251,481 | 0.82 | 247,358 | 0.84 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
