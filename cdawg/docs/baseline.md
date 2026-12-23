# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2. Every figure here is measured in simulation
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
| ai_decode | 255,513 | 355,782 | 0.72 | 366,288 | 0.70 |
| ai_fp16 | 18,915 | 22,115 | 0.86 | 26,232 | 0.72 |
| ai_fp32_blocked | 148,494 | 80,922 | 1.84 | 124,601 | 1.19 |
| coremark | 477,427 | 171,626 | 2.78 | 232,581 | 2.05 |
| interpreter | 393,111 | 324,899 | 1.21 | 386,204 | 1.02 |
| matrix | 151,725 | 42,987 | 3.53 | 73,104 | 2.08 |
| mem_chain | 410,025 | 2,463,238 | 0.17 | 2,461,098 | 0.17 |
| mem_pages | 127,491 | 151,747 | 0.84 | 352,166 | 0.36 |
| mem_random | 98,721 | 56,635 | 1.74 | 176,066 | 0.56 |
| mem_stride | 65,970 | 58,549 | 1.13 | 130,536 | 0.50 |
| mem_triad | 1,180,069 | 428,308 | 2.76 | 429,074 | 2.75 |
| sieve | 316,894 | 100,784 | 3.14 | 129,827 | 2.44 |
| sort | 291,152 | 203,788 | 1.43 | 225,890 | 1.29 |
| string_scan | 545,267 | 303,663 | 1.80 | 388,472 | 1.40 |
| tree_search | 207,008 | 242,987 | 0.85 | 247,798 | 0.84 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
