# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2; the cycles are rewritten whenever a change is meant to move them, last on 2026-12-25. Every figure here is measured in simulation
unless it is marked otherwise.

| Check | Result | Compared by |
|---|---|---|
| Architecture tests, big core | 4,591 of 4,591 pass in 90 suites ([list](baseline_suites.txt)) | `make -C cdawg regress` |
| Lint, both cores, one and four of them, and two of each | 3 known messages ([list](lint_known.txt)) | `make -C cdawg lint` |
| Cycles and instructions | below ([list](baseline_cycles.txt)) | `make -C cdawg cycles` |
| Area, timing, power | unavailable: no synthesis library or power tool is installed ([EDA.md](../EDA.md)) | - |

## Cycles

Whole programs, start-up included, so the numbers are higher than those in [SPEC.md](../SPEC.md), which count only the timed part.
The memory model has a fixed latency of 100 cycles. Instruction counts differ slightly between the cores where a program prints its own cycle count.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, small | IPC, small |
|---|---|---|---|---|---|
| ai_decode | 255,517 | 356,335 | 0.72 | 366,288 | 0.70 |
| ai_fp16 | 18,918 | 22,114 | 0.86 | 26,233 | 0.72 |
| ai_fp32_blocked | 148,500 | 80,912 | 1.84 | 124,599 | 1.19 |
| coremark | 477,427 | 170,846 | 2.79 | 232,800 | 2.05 |
| interpreter | 393,111 | 323,382 | 1.22 | 365,539 | 1.08 |
| matrix | 151,727 | 42,975 | 3.53 | 73,101 | 2.08 |
| mem_chain | 410,029 | 2,463,237 | 0.17 | 2,461,098 | 0.17 |
| mem_pages | 127,497 | 151,842 | 0.84 | 352,165 | 0.36 |
| mem_random | 98,727 | 56,698 | 1.74 | 175,999 | 0.56 |
| mem_stride | 65,976 | 58,572 | 1.13 | 128,686 | 0.51 |
| mem_triad | 1,180,075 | 428,307 | 2.76 | 429,074 | 2.75 |
| sieve | 316,894 | 100,649 | 3.15 | 129,834 | 2.44 |
| sort | 291,154 | 203,688 | 1.43 | 225,905 | 1.29 |
| string_scan | 545,267 | 300,600 | 1.81 | 385,031 | 1.42 |
| tree_search | 207,008 | 242,944 | 0.85 | 247,699 | 0.84 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
