# Baseline

What the checks compare with. Recorded 2026-12-22 for the first RTL with a coherent L2; the cycles are rewritten whenever a change is meant to move them, last on 2026-12-26 for the changes under "Wider after all" in SPEC.md. Every figure here is measured in simulation
unless it is marked otherwise.

| Check | Result | Compared by |
|---|---|---|
| Architecture tests, big core | 4,591 of 4,591 pass in 90 suites ([list](baseline_suites.txt)) | `make -C cdawg regress` |
| Lint, the three cores, one and four of them, and builds of two and three sizes | 2 known messages ([list](lint_known.txt)) | `make -C cdawg lint` |
| Cycles and instructions | below ([list](baseline_cycles.txt)) | `make -C cdawg cycles` |
| Area, timing, power | unavailable: no synthesis library or power tool is installed ([EDA.md](../EDA.md)) | - |

## Cycles

Whole programs, start-up included, so the numbers are higher than those in [SPEC.md](../SPEC.md), which count only the timed part.
The memory model has a fixed latency of 100 cycles. Instruction counts differ slightly between the cores where a program prints its own cycle count.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, mid | IPC, mid | Cycles, small | IPC, small |
|---|---|---|---|---|---|---|---|
| ai_decode | 255,473 | 179,105 | 1.43 | 191,765 | 1.33 | 202,216 | 1.26 |
| ai_fp16 | 18,902 | 13,157 | 1.44 | 21,088 | 0.90 | 23,674 | 0.80 |
| ai_fp32_blocked | 148,476 | 47,289 | 3.14 | 79,981 | 1.86 | 80,991 | 1.83 |
| coremark | 477,427 | 155,566 | 3.07 | 176,057 | 2.71 | 206,953 | 2.31 |
| int_chains | 295,406 | 127,951 | 2.31 | 131,258 | 2.25 | 132,783 | 2.22 |
| interpreter | 393,111 | 85,234 | 4.61 | 88,878 | 4.42 | 123,319 | 3.19 |
| matrix | 151,716 | 27,552 | 5.51 | 29,534 | 5.14 | 40,106 | 3.78 |
| mem_chain | 409,749 | 2,205,047 | 0.19 | 2,206,020 | 0.19 | 2,221,462 | 0.18 |
| mem_pages | 127,211 | 143,396 | 0.89 | 197,347 | 0.64 | 315,224 | 0.40 |
| mem_random | 98,437 | 45,812 | 2.15 | 63,285 | 1.56 | 120,299 | 0.82 |
| mem_stride | 65,686 | 51,642 | 1.27 | 57,544 | 1.14 | 110,885 | 0.59 |
| mem_triad | 1,179,787 | 180,834 | 6.52 | 223,736 | 5.27 | 295,568 | 3.99 |
| sieve | 316,878 | 80,557 | 3.93 | 90,612 | 3.50 | 103,774 | 3.05 |
| sort | 291,145 | 194,536 | 1.50 | 203,413 | 1.43 | 212,263 | 1.37 |
| string_scan | 545,267 | 249,613 | 2.18 | 320,526 | 1.70 | 351,086 | 1.55 |
| tree_search | 207,008 | 243,942 | 0.85 | 240,151 | 0.86 | 254,162 | 0.81 |

CoreMark is `benchmarks/coremark`, two iterations; `mem_*` is `bench/mem.c`, `ai_*` is `bench/ai.c` in groups of up to four vector
registers, and the rest is `bench/kernels.c`.

Embench (`addins/embench-iot`), added on 2026-12-26: whole programs that were not written for this core. `cubic` is missing because it needs a
mathematical library. `bench/build_set.sh` builds them with GCC's `-O2` and mostly an eighth of their usual repeats, so these are not Embench
scores.

| Program | Instructions (big) | Cycles, big | IPC, big | Cycles, mid | IPC, mid | Cycles, small | IPC, small |
|---|---|---|---|---|---|---|---|
| aha-mont64 | 239,494 | 59,567 | 4.02 | 69,643 | 3.44 | 69,730 | 3.43 |
| crc32 | 518,454 | 202,135 | 2.56 | 203,803 | 2.54 | 204,461 | 2.54 |
| edn | 437,938 | 81,802 | 5.35 | 88,829 | 4.93 | 113,296 | 3.87 |
| huffbench | 384,623 | 150,819 | 2.55 | 171,379 | 2.24 | 194,396 | 1.98 |
| matmult-int | 448,085 | 76,984 | 5.82 | 89,029 | 5.03 | 124,843 | 3.59 |
| md5sum | 250,970 | 70,879 | 3.54 | 70,431 | 3.56 | 67,728 | 3.71 |
| minver | 439,333 | 107,637 | 4.08 | 128,728 | 3.41 | 153,479 | 2.86 |
| nbody | 158,624 | 182,053 | 0.87 | 182,093 | 0.87 | 182,206 | 0.87 |
| nettle-aes | 495,624 | 78,376 | 6.32 | 103,626 | 4.78 | 129,288 | 3.83 |
| nettle-sha256 | 338,504 | 57,415 | 5.90 | 79,577 | 4.25 | 88,737 | 3.81 |
| nsichneu | 319,969 | 75,853 | 4.22 | 89,077 | 3.59 | 92,848 | 3.45 |
| picojpeg | 553,788 | 126,337 | 4.38 | 144,904 | 3.82 | 170,528 | 3.25 |
| primecount | 1,991,784 | 839,388 | 2.37 | 882,956 | 2.26 | 958,460 | 2.08 |
| qrduino | 566,065 | 251,512 | 2.25 | 279,010 | 2.03 | 311,968 | 1.81 |
| sglib-combined | 330,173 | 147,039 | 2.25 | 160,842 | 2.05 | 186,800 | 1.77 |
| slre | 331,075 | 69,709 | 4.75 | 71,143 | 4.65 | 101,939 | 3.25 |
| st | 282,846 | 173,862 | 1.63 | 181,650 | 1.56 | 189,340 | 1.49 |
| statemate | 203,492 | 63,292 | 3.22 | 63,224 | 3.22 | 66,986 | 3.04 |
| tarfind | 160,692 | 50,008 | 3.21 | 52,963 | 3.03 | 58,429 | 2.75 |
| ud | 288,600 | 46,668 | 6.18 | 59,901 | 4.82 | 81,242 | 3.55 |
| wikisort | 700,303 | 179,326 | 3.91 | 193,849 | 3.61 | 236,053 | 2.97 |

## Changing the baseline

`UPDATE=1 cdawg/run_cycles.sh` rewrites the cycle list. Do that only for a change meant to affect timing, and explain it in SPEC.md.
Compiler versions matter: these are for GCC 16.2.0. The suite list changes only when the architecture tests are rebuilt.
