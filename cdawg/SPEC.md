# CDAWG target specification and status

The target is the "P870+" v2.0 feature list. This page compares it with the RTL as of 2026-12-22.
Status: **done**, **part** (exists, smaller or simpler than the target), **todo**, **blocked** (no stable definition or tools).

## Core

| Target | Now | Status |
|---|---|---|
| 48-byte fetch, 8-wide decode/rename | up to 64-byte, 6-wide | part |
| 8-wide retire | 8-wide | done |
| 384-entry fused ROB (1,536 only if every entry holds four instructions) | 256 entries, no fusion | part |
| 8-table TAGE, 2,048 BTB, 64 RAS, 4K indirect predictor | 6 tables, 4,096 BTB, 32 RAS, 1,024-entry indirect predictor | part |
| 2K-op micro-op cache, loop streaming | - | todo |
| Fusion: lui+addi, auipc+jalr, load/store pairs, compare-branch | - | todo |
| Move and zero elimination, stack-pointer tracking | - | todo |
| 320 integer + 288 FP registers | 512, shared by both | part |
| 6 ALU, 2 branch | 4 ALU, 2 of them branch | part |
| Scalar F, D, Zfh, Zfa | 2 FMA pipes (4 cycles), 1 divide/square root | done |
| 4 x 256-bit vector lanes, vector crypto | all instructions, 128-bit registers, 2 x 128-bit pipes out of order; uncommon ones one element per cycle | part |

## Memory

| Target | Now | Status |
|---|---|---|
| 3 load + 1 store address | 2 load + 1 store address, 2 store data | part |
| 64-entry load queue, 48-entry store queue | 128 and 64, already larger; kept | done |
| Store-set prediction, zero-cycle forwarding | PC-indexed wait table, normal forwarding | part |
| 48 KB L0-D, 192 KB L1.5-D, 64 KB L1-I | 32 KB L1D, 32 KB L1I | part |
| L2 up to 8 MB, ECC, shared by 4 coherent cores | 512 KB, private, no ECC | part |
| 32-entry I-TLB, 64-entry D-TLB, 2,048-entry L2 TLB | same sizes; one page walker; Sv39/48/57, Svnapot, Svinval | done |
| Stride and stream prefetch | both | done |
| Data-dependent prefetcher | - | todo |

## ISA and security

Compiler: GCC 16.2. Model: Sail 0.17.1. Tests: the pinned riscv-arch-test. Checked locally by name.

| Extension | GCC | Sail | Tests | Status |
|---|---|---|---|---|
| Zicond | yes | yes | yes | done |
| V, Zvfh | yes | yes | yes | done; slow, see above |
| Zabha, Zawrs, Zimop, Zcmop, Zicbom, Zicboz, Zicbop, Svadu, Svpbmt | yes | yes | yes | done |
| H, Sv39x4/48x4/57x4, Sh* | yes | yes | yes | done |
| Ssnpm, Smnpm, Smmpm, Smstateen, Ssstateen, Sscofpmf | yes | yes | yes | todo |
| Zicfilp, Zicfiss | yes | yes | yes | todo |
| Zvbb, Zvbc, Zvkg, Zvkned, Zvknha/b, Zvksed, Zvksh | yes | yes | yes | done. Sail 0.17.1 wrongly wants the scalar-key register of the `.vs` forms aligned; fixed after that release |
| Zkt | n/a | yes | no | todo; integer divide is variable-latency, but Zkt does not cover divide |
| Zalasr | no | not listed | no | todo, needs a newer assembler |
| VME | no | not listed | no | **blocked**: task-group charter approved February 2026; no ratified text found |
| CHERI | no | not listed | no | **blocked** on tools: needs a CHERI compiler and model |
| Zimte, supervisor domains, CoVE | no | not listed | no | **blocked**: ratification status not confirmed |

## Points to settle

- **Data-dependent prefetching against Zkt.** Such a prefetcher dereferences values that look like pointers, so it can leak
  secrets from constant-time code (GoFetch, on Apple M-series). It must be off whenever the constant-time mode is on.
- **CHERI is a different base architecture**, not an add-on: 128-bit registers and pointers, tagged memory and a new ABI.
  It should be a separate configuration, or be chosen before the register file and caches are resized.
- **CHI, CXL 3.1 and NVLink Fusion** need licensed specifications or IP and partner hardware to test against.
  An open coherent bus between cores is achievable here; those links are not.
- **Zabha, Zicfilp and Zicfiss are not mandatory in RVA23**; the profile lists them as development options.
- **Clock-dependent targets** (3-cycle L0, power gating) mean nothing until the design is synthesized.

## What the measurements say

Dispatch slots lost, from `+stats` on CoreMark and the kernels in `bench/kernels.c`:

- Branchy code (sort, tree search, interpreter, string scan) loses about half its slots to mispredicted paths and the refill
  after them, and 20 to 40% to fetch bandwidth. The instruction cache costs almost nothing in any of them.
- Floating-point loops wait on a full ROB; CoreMark waits on its schedulers.

What each change bought:

- Waking a load's dependents before the hit is confirmed: CoreMark 182,797 to 163,707 cycles.
- One queue per port, 24 entries for integer and 32 for memory: 159,412 cycles, and select logic 21 levels deep instead of 44.
- Predicting indirect jumps from the path taken: interpreter 350,919 to 91,639 cycles.
- Fetching both halves of a line when the lower has no taken branch: sieve 133,041 to 103,815 cycles, CoreMark 159,745 to
  154,439.
- Direction tables of 512 / 1,024 / 2,048 entries: string scan 261,625 / 238,987 / 219,147 cycles, little change elsewhere.
  1,024 is used.

Vector pipes, cycles for the loops in `bench/vec.c` (big core; `bench/run_vec.sh`):

| Loop | Scalar | Vector, one element at a time | Vector pipes |
|---|---|---|---|
| daxpy | 16,090 | 252,106 | 8,157 |
| Float dot product | 31,297 | 160,538 | 8,313 |
| Copy bytes | 6,286 | 287,811 | 5,758 |
| Byte differences | 40,826 | 428,166 | 12,044 |
| Integer matrix | 45,792 | 437,350 | 8,521 |
| Pixel blend | 32,126 | 369,100 | 5,562 |

## Two sizes from one source

`rtl/ooo_pkg.sv` holds both. The small core has the same pipes with width 3 instead of 6, a 64-entry ROB instead of 256, 256
physical registers instead of 512, and schedulers, queues and predictor tables a quarter to a half the size.

| Cycles | Big | Small |
|---|---|---|
| CoreMark | 154,439 | 198,462 |
| Sort | 202,459 | 217,166 |
| Tree search | 170,806 | 173,028 |
| Interpreter | 91,636 | 98,452 |
| Sieve | 103,815 | 128,501 |
| Matrix multiply | 46,135 | 65,706 |
| String scan | 228,535 | 279,142 |

Area, energy and clock speed have not been measured for either.

## Still to verify

- [ ] Boot Linux on the CDAWG core. Needs a kernel and root filesystem image, built with `linux/` (Buildroot) on a Linux host or
      in Docker. Not attempted yet.
- [ ] Run CVW's full `regression-wally`. It tests the stock Wally core, not CDAWG, and is needed because this branch changes
      `src/cvw.sv`, `src/ifu/bpred/` and `config/derivlist.txt`. The script calls `os.sched_getaffinity`, which macOS lacks.

## Still to build: energy counters

- [ ] Count energy events in the simulator (register reads and writes, scheduler wake-ups, cache, TLB and predictor reads,
      arithmetic operations, wrong-path work) and report relative energy per instruction beside cycles for every benchmark. Push to
      `cdawg-ooo` once it passes the tests. Needs no EDA tool; see [EDA.md](EDA.md).

## Order of work

1. Boot Linux. (Address translation, PMP, a PLIC model and the privileged tests are done.)
2. Fusion, move/zero elimination, larger predictor, 8-wide.
3. Vector: a second floating-point pipe, 16-bit and reducing floating point, strided and indexed memory at speed. (Two 128-bit out-of-order
   pipes for the common instructions are done; the rest are correct but serial.)
4. Remaining RVA23 pieces: pointer masking, state enables, counter overflow. (The hypervisor is done.)
5. Cache hierarchy, then coherence for 4 cores.
6. Micro-op cache, stack-pointer tracking, data-dependent prefetcher with a constant-time switch.
7. Matrix, once VME has stable text. Zicfilp and Zicfiss can go in at any point.
