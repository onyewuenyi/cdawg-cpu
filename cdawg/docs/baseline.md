# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2; the cycles are rewritten whenever a change is meant to move them, last on 2026-12-27 for the changes under "What other people's programs showed" in SPEC.md. Every figure here is measured in simulation
unless it is marked otherwise.

| Check | Result | Compared by |
|---|---|---|
| Architecture tests, big core | 4,591 of 4,591 pass in 90 suites ([list](baseline_suites.txt)) | `make -C cdawg regress` |
| Lint, the three cores, one and four of them, and builds of two and three sizes | 1 known message ([list](lint_known.txt)) | `make -C cdawg lint` |
| Cycles and instructions | below ([list](baseline_cycles.txt)) | `make -C cdawg cycles` |
| Area, timing, power | unavailable: no synthesis library or power tool is installed ([EDA.md](../EDA.md)) | - |

## Cycles

Whole programs, start-up included, so the numbers are higher than those in [SPEC.md](../SPEC.md), which count only the timed part.
The memory model has a fixed latency of 100 cycles. Instruction counts differ slightly between the cores where a program prints its own cycle count.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, mid | IPC, mid | Cycles, small | IPC, small |
|---|---|---|---|---|---|---|---|
| ai_decode | 255,426 | 179,489 | 1.42 | 191,730 | 1.33 | 202,156 | 1.26 |
| ai_fp16 | 18,903 | 13,123 | 1.44 | 21,054 | 0.90 | 23,702 | 0.80 |
| ai_fp32_blocked | 148,477 | 47,215 | 3.14 | 79,914 | 1.86 | 80,924 | 1.83 |
| coremark | 477,427 | 150,978 | 3.16 | 172,863 | 2.76 | 204,241 | 2.34 |
| int_chains | 295,406 | 127,960 | 2.31 | 131,206 | 2.25 | 132,760 | 2.23 |
| interpreter | 393,111 | 84,471 | 4.65 | 88,769 | 4.43 | 123,286 | 3.19 |
| matrix | 151,716 | 27,536 | 5.51 | 29,482 | 5.15 | 40,079 | 3.79 |
| mem_chain | 409,749 | 2,204,524 | 0.19 | 2,205,767 | 0.19 | 2,221,216 | 0.18 |
| mem_pages | 127,211 | 142,666 | 0.89 | 197,754 | 0.64 | 315,404 | 0.40 |
| mem_random | 98,437 | 47,572 | 2.07 | 63,215 | 1.56 | 120,286 | 0.82 |
| mem_stride | 65,686 | 51,342 | 1.28 | 57,867 | 1.14 | 110,812 | 0.59 |
| mem_triad | 1,179,853 | 170,750 | 6.91 | 226,784 | 5.20 | 295,565 | 3.99 |
| sieve | 316,878 | 80,288 | 3.95 | 90,338 | 3.51 | 103,719 | 3.06 |
| sort | 291,145 | 193,313 | 1.51 | 202,885 | 1.44 | 210,184 | 1.39 |
| string_scan | 545,269 | 249,343 | 2.19 | 320,896 | 1.70 | 350,926 | 1.55 |
| tree_search | 207,008 | 243,977 | 0.85 | 240,224 | 0.86 | 254,136 | 0.81 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

Embench (`addins/embench-iot`), added on 2026-12-26: whole programs that were not written for this core. `cubic` is missing because it needs a
mathematical library. `bench/build_set.sh` builds them with GCC's `-O2` and mostly an eighth of their usual repeats, so these are not Embench
scores.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, mid | IPC, mid | Cycles, small | IPC, small |
|---|---|---|---|---|---|---|---|
| aha-mont64 | 239,494 | 59,396 | 4.03 | 69,621 | 3.44 | 69,708 | 3.44 |
| crc32 | 518,454 | 202,131 | 2.56 | 203,782 | 2.54 | 204,443 | 2.54 |
| edn | 437,938 | 80,985 | 5.41 | 88,357 | 4.96 | 112,874 | 3.88 |
| huffbench | 384,623 | 150,558 | 2.55 | 170,290 | 2.26 | 193,114 | 1.99 |
| matmult-int | 448,085 | 75,053 | 5.97 | 87,165 | 5.14 | 123,605 | 3.63 |
| md5sum | 250,970 | 70,632 | 3.55 | 70,200 | 3.58 | 67,540 | 3.72 |
| minver | 439,333 | 107,445 | 4.09 | 127,958 | 3.43 | 153,466 | 2.86 |
| nbody | 158,624 | 182,052 | 0.87 | 182,101 | 0.87 | 182,191 | 0.87 |
| nettle-aes | 495,624 | 78,676 | 6.30 | 103,588 | 4.78 | 129,388 | 3.83 |
| nettle-sha256 | 338,495 | 57,470 | 5.89 | 79,045 | 4.28 | 88,359 | 3.83 |
| nsichneu | 319,961 | 74,811 | 4.28 | 87,948 | 3.64 | 91,496 | 3.50 |
| picojpeg | 553,788 | 118,428 | 4.68 | 138,320 | 4.00 | 168,153 | 3.29 |
| primecount | 1,991,784 | 840,678 | 2.37 | 848,627 | 2.35 | 944,960 | 2.11 |
| qrduino | 566,065 | 251,773 | 2.25 | 279,538 | 2.03 | 311,895 | 1.81 |
| sglib-combined | 330,173 | 129,076 | 2.56 | 145,417 | 2.27 | 175,208 | 1.88 |
| slre | 331,074 | 56,317 | 5.88 | 67,282 | 4.92 | 100,714 | 3.29 |
| st | 282,846 | 173,861 | 1.63 | 181,650 | 1.56 | 189,334 | 1.49 |
| statemate | 203,492 | 62,504 | 3.26 | 62,463 | 3.26 | 65,211 | 3.12 |
| tarfind | 160,692 | 50,170 | 3.20 | 52,402 | 3.07 | 58,393 | 2.75 |
| ud | 288,600 | 46,462 | 6.21 | 58,903 | 4.90 | 81,151 | 3.56 |
| wikisort | 700,303 | 172,026 | 4.07 | 190,450 | 3.68 | 231,422 | 3.03 |

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
