# CDAWG target specification and status

The target is the "P870+" v2.0 feature list. This page compares it with the RTL as of 2026-12-22.
Status: **done**, **part** (exists, smaller or simpler than the target), **todo**, **blocked** (no stable definition or tools).

## Core

| Target | Now | Status |
|---|---|---|
| 48-byte fetch, 8-wide decode/rename | up to 64-byte, 6-wide | part |
| 8-wide retire | 8-wide | done |
| 384-entry fused ROB (1,536 only if every entry holds four instructions) | 256 entries, one instruction each | part |
| 8-table TAGE, 2,048 BTB, 64 RAS, 4K indirect predictor | 6 tables, 4,096 BTB, 32 RAS, 1,024-entry indirect predictor | part |
| 2K-op micro-op cache, loop streaming | - | todo |
| Fusion: lui+addi, auipc+jalr, load/store pairs, compare-branch | a load absorbs the add, addi or shift-and-add before it | part |
| Move and zero elimination, stack-pointer tracking | moves and zeroing, integer and FP | part |
| 320 integer + 288 FP registers | 512, shared by both | part |
| 6 ALU, 2 branch | 4 ALU, 2 of them branch | part |
| Scalar F, D, Zfh, Zfa | 2 FMA pipes (4 cycles), 1 divide/square root | done |
| 4 x 256-bit vector lanes, vector crypto | all instructions, 128-bit registers, 2 x 128-bit pipes out of order; uncommon ones one element per cycle | part |

## Memory

| Target | Now | Status |
|---|---|---|
| 3 load + 1 store address | 2 load + 1 store address, 2 store data | part |
| 64-entry load queue, 48-entry store queue | 128 and 64, already larger; kept | done |
| Store-set prediction, zero-cycle forwarding | PC-indexed store distance with confidence, normal forwarding | part |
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
| Ssnpm, Smnpm, Smmpm, Smstateen, Ssstateen, Sscofpmf | yes | yes | yes | done |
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

The next group is for the whole CoreMark program, 184,156 cycles before it and 171,698 after:

- Fetching two blocks that lie in different lines: matrix multiply 46,146 to 36,480 cycles, CoreMark to 179,848.
- Move and zero elimination: CoreMark to 176,916. It fills schedulers sooner, so ties between ports now go to those without branches.
- A misprediction claims an entry in two predictor tables, not one: string scan 227,750 to 208,387 (mean of six data sets),
  CoreMark to 175,635.
- Loads that do the preceding add: tree search 169,632 to 152,163, interpreter 94,029 to 89,980, CoreMark to 174,502. Sort got
  *slower*, 197,649 to 202,734 (mean of six): loads now ran ahead of the stores before them, collided a few times, and were then made
  to wait every time.
- Waiting only for the store that was hit, and only while waiting pays: CoreMark to 171,698, sort to 190,976.

Tried and left out, because the gain was under 1% almost everywhere: 48-entry memory schedulers (CoreMark 1.1%), 32-entry integer
schedulers (0.5%), 128 checkpoints (0.9%), a 128-entry fetch queue (none), a 512-entry ROB (matrix multiply 12%, otherwise none).
Sort's mispredictions come from comparing random data; none of the predictor changes tried reduced them much.

Memory (`bench/run_mem.sh`, latency 100): 32 outstanding L1D misses instead of 16, and loads that sleep instead of retrying when all
are taken. 256-byte stride 109,152 to 56,492 cycles, independent random loads 115,387 to 55,734. The older random-load figures
(102,584 to 113,453) measured the benchmark's own random-number chain, not memory; the benchmark now takes its index from the loop
counter. The small core goes from 8 to 16 misses: stride 225,294 to 128,348, random 220,943 to 175,571.

Estimated before building, with a timing model run over 300,000 committed instructions (fewer cycles; the model is rough, so only
the large differences mean anything):

| | CoreMark | Sort | Tree | Interpreter | Sieve | String scan |
|---|---|---|---|---|---|---|
| 8-wide | 1.9% | 2.1% | 0.0% | 0.8% | 7.3% | 0.7% |
| Two taken branches per cycle | 2.2% | 4.6% | 0.8% | 19.9% | 8.3% | 2.5% |
| Micro-op cache (one cycle less refill) | 1.3% | 5.3% | 0.8% | 0.6% | 2.3% | 4.4% |
| Value prediction, last value or stride | 0.0% | 0.5% | 0.3% | 0.0% | 0.7% | 0.1% |

- Two taken branches per cycle is the one worth building next.
- Memory renaming would save 29% on CoreMark with perfect guesses, and nothing with a predictor that expects the same store distance
  as before: the loads that matter walk a list that was just reversed, so the distance changes every time.
- 8-wide, the micro-op cache and value prediction are not justified by these programs. SMT was not modelled; core tiers are preferred.

Vector pipes, cycles for the loops in `bench/vec.c` (big core; `bench/run_vec.sh`):

| Loop | Scalar | Vector, one element at a time | Vector pipes |
|---|---|---|---|
| daxpy | 16,090 | 252,106 | 8,157 |
| Float dot product | 31,297 | 160,538 | 8,313 |
| Copy bytes | 6,286 | 287,811 | 5,758 |
| Byte differences | 40,826 | 428,166 | 12,044 |
| Integer matrix | 45,792 | 437,350 | 8,521 |
| Pixel blend | 32,126 | 369,100 | 5,562 |

## AI-style work, and what it says to build

`bench/ai.c` holds small stand-ins for the CPU side of AI serving; `bench/run_ai.sh` runs them as scalar code, vector code, and vector
code in groups of up to four registers (x4). `+stats` now ends with memory traffic, reads in flight and a one-line verdict on what
limits the program. Big core, cycles:

| Kernel | Scalar | Vector | Vector x4 | Limited by (best vector version, else scalar) |
|---|---|---|---|---|
| Prefill, int8 | 449,054 | 223,839 | 55,394 | dependencies or execution units: 4.7 multiply-adds per cycle |
| Prefill, fp16 | 117,705 | 333,364 | 268,347 | the serial vector engine: vector code is slower than scalar |
| Decode, int8, 768 KiB | 1,350,989 | 765,621 | 282,074 | dependencies or execution units; memory bus 13% busy |
| Decode, fp32, 768 KiB | 749,053 | 223,642 | 131,896 | dependencies or execution units: 1.5 multiply-adds per cycle, one pipe can do 4 |
| Attention over KV cache | 513,117 | 180,101 | 154,625 | dependencies or execution units; memory bus 21% busy |
| Embedding lookup | 453,758 | 143,650 | 142,798 | dependencies or execution units; 3 reads in flight, 32 possible |
| Embedding lookup, 4K pages | 538,071 | 185,876 | 185,295 | address translation: the page walker is busy 54% of the time |
| Tokenizer | 265,204 | - | - | branch prediction: 69% of slots |
| Graph search | 1,989,434 | - | - | memory latency, then branch prediction |

Limits of these numbers: the memory model has a fixed 100-cycle latency and moves up to 32 bytes per cycle, more than many real
systems give one core. The kernels are small and synthetic, with no real model, tokenizer or data set. The verdict is a rule of
thumb: it does not separate waiting for an operand from waiting for a unit.

An AI-era research agenda (2026-12-22) proposes adaptive memory, vector and matrix execution, front-end throughput, adaptive
resources and heterogeneous cores. Ranked by what was measured here:

| Item | Evidence | Decision |
|---|---|---|
| fp16 and widening FP in the vector pipes | vector code 2.3 to 2.8 times slower than scalar | first |
| int8 dot product (four multiplies per lane), second vector FP pipe | decode and prefill wait on arithmetic, not memory | second |
| Several page walks at once | 4K pages cost embedding lookup 30%, walker busy 54% | third |
| Two taken branches per cycle | estimate above: interpreter 20%, sieve 8%; does nothing for the tokenizer, which mispredicts | fourth |
| Tokenizer and graph mispredictions | 69% and 41% of slots | study per branch first |
| Matrix engine | int8 is far from what the vector pipes could do | after the dot product; needs a stable specification |
| Adaptive prefetch, cache bypass, replacement | nothing here is limited by bandwidth or pollution | wait for a program that shows it |
| Adaptive queue and miss limits | a larger window gained under 1% almost everywhere | wait; would save energy more than time |
| Gather and scatter at speed | not measured | add a kernel first |
| Energy per instruction | not measured | the counters below, still to build |
| Core tiers, workload classification, coherence, CXL | needs more than one core | after coherence |
| SMT | not measured | core tiers preferred |

The agenda expects decode to be limited by memory bandwidth. On this core it is not, yet: arithmetic is slow enough that one core
leaves the bus mostly idle. That should change as the first two items are done, so measure again after each.

## Two sizes from one source

`rtl/ooo_pkg.sv` holds both. The small core has the same pipes with width 3 instead of 6, a 64-entry ROB instead of 256, 256
physical registers instead of 512, and schedulers, queues and predictor tables a quarter to a half the size.

| Cycles | Big | Small |
|---|---|---|
| CoreMark | 142,425 | 196,082 |
| Sort | 189,493 | 209,304 |
| Tree search | 152,152 | 154,120 |
| Interpreter | 89,968 | 93,996 |
| Sieve | 100,716 | 129,278 |
| Matrix multiply | 36,125 | 65,424 |
| String scan | 204,307 | 285,375 |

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
2. fp16 and widening floating point in the vector pipes, the int8 dot product, then concurrent page walks (see the AI table).
   After them two taken branches per cycle and more fusion (pairs with the same destination, compare-branch). (Move elimination and load-address
   fusion are done; 8-wide and a micro-op cache wait for a program that needs them.)
3. Vector: a second floating-point pipe, reducing floating point, strided and indexed memory at speed. (Two 128-bit out-of-order
   pipes for the common instructions are done; the rest are correct but serial.)
4. (Done: the hypervisor, pointer masking, state enables and counter overflow.)
5. Cache hierarchy, then coherence for 4 cores.
6. Stack-pointer tracking, data-dependent prefetcher with a constant-time switch.
7. Matrix, once VME has stable text. Zicfilp and Zicfiss can go in at any point.
