# CDAWG target specification and status

The target is the "P870+" v2.0 feature list. This page compares it with the RTL as of 2026-12-22.
Status: **done**, **part** (exists, smaller or simpler than the target), **todo**, **blocked** (no stable definition or tools).

## Core

| Target | Now | Status |
|---|---|---|
| 48-byte fetch, 8-wide decode/rename | up to 64-byte, 6-wide | part |
| 8-wide retire | 8-wide | done |
| 384-entry fused ROB (1,536 only if every entry holds four instructions) | 128 groups of up to 4 instructions (512 only if every group is full), the registers they write in a separate log | part |
| 8-table TAGE, 2,048 BTB, 64 RAS, 4K indirect predictor | 6 tables, 4,096 BTB, 32 RAS, 1,024-entry indirect predictor | part |
| 2K-op micro-op cache, loop streaming | - | todo |
| Fusion: lui+addi, auipc+jalr, load/store pairs, compare-branch | a load absorbs the add, addi or shift-and-add before it; lui+addi and auipc+addi become one constant at rename, so a jalr or load after them does not wait | part |
| Move and zero elimination, stack-pointer tracking | moves and zeroing, integer and FP; constants, nops and direct jumps also finish at rename | part |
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
| L2 up to 8 MB, ECC, shared by 4 coherent cores | 4 MB shared by 4 coherent cores (`CORES=4`, or cores of two or three sizes together with `TIER=mixed` and `TIER=three`), 512 KB with one core; no ECC | part |
| 32-entry I-TLB, 64-entry D-TLB, 2,048-entry L2 TLB | same sizes; 4 data page walks and 1 instruction walk at once; Sv39/48/57, Svnapot, Svinval | done |
| Stride and stream prefetch | both | done |
| Data-dependent prefetcher | - | todo |

## ISA and security

Compiler: GCC 16.2. Model: Sail 0.17.1. Tests: the pinned riscv-arch-test. Checked locally by name.

| Extension | GCC | Sail | Tests | Status |
|---|---|---|---|---|
| Zicond | yes | yes | yes | done |
| V, Zvfh | yes | yes | yes | done; uncommon instructions are slow, see above |
| Zvdot4a8i (draft 0.1, was Zvqdotq) | no | no | no | done as an experiment, off until enabled by a custom CSR; own test only |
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
- Floating-point loops waited on a full ROB and CoreMark on its schedulers. Since the dispatch buffers and the grouped ROB (below),
  both wait mostly on branch checkpoints: 25% of matrix multiply's slots and 20% of CoreMark's.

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

- Two taken branches per cycle was the one worth building. Built, it is worth 14% on the interpreter (89,968 to 77,188 cycles), where 45% of
  fetches now follow two, and under 0.5% on sort, sieve, string scan and CoreMark. The estimates for those were too high: the sieve's loop
  spans two blocks, so one cycle already fetched all of it, and fetch was not what limited the others. The table that guesses the
  second block is right 97% of the time on the interpreter; a wrong guess wastes half a fetch and is never a misprediction.
  Scalar int8 prefill got 2% slower and scalar int8 decode 1% faster. A table of 512 entries instead of 2,048 does as well to within 0.4%, but these
  programs are small.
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
limits the program. Big core, cycles, measured again on 2026-12-25 after the changes listed under "Ideas from Apple's cores":

| Kernel | Scalar | Vector | Vector x4 | Limited by (best vector version, else scalar) |
|---|---|---|---|---|
| Prefill, int8 | 438,375 | 206,937 | 55,257; 21,584 with dot product | with dot product, branch prediction: 39% of slots |
| Prefill, fp16 | 108,031 | 32,764 | 7,711 | vector registers: rename stops for one in 49% of slots |
| Prefill, fp32, four tokens at once | 243,736 | - | 33,301 | by count, the two floating-point pipes: 8 pieces of multiply-add an iteration; a shorter chain did not move it |
| Decode, int8, 768 KiB | 1,317,698 | 745,461 | 250,822; 128,974 with dot product | a full vector scheduler (63% of slots); memory bus 29% busy |
| Decode, fp32, 768 KiB | 739,187 | 210,118 | 116,092 | a full vector scheduler (51%), load queue (16%); memory bus 32% busy |
| Attention over KV cache | 498,915 | 150,111 | 116,527 | store-data scheduler (31%), vector scheduler (19%), load queue (15%) |
| Embedding lookup | 363,381 | 98,083 | 98,112 | store-data scheduler (51% of slots); 5 reads in flight, 32 possible |
| Embedding lookup, 4K pages | 413,400 | 119,083 | 119,949 | address translation: a page walk is under way 64% of the time |
| Tokenizer | 265,973 | - | - | branch prediction: 75% of slots |
| Graph search | 1,794,693 | - | - | branch prediction (51% of slots), then fetch (23%) |

Against the core of 2026-12-23: embedding lookup 144,076 to 98,083, fp32 prefill 51,833 to 33,301, fp16 prefill 14,863 to 7,711,
attention 121,344 to 116,527, int8 decode 258,941 to 250,822; int8 decode with the dot product is slower, 107,456 to 128,974
(see the vector registers under "Ideas from Apple's cores").

The first items below were built from an earlier version of this table. What each bought:

- **fp16 and widening floating point in the pipes**: fp16 prefill 333,364 to 38,583 cycles (x4: 268,347 to 24,769). It had been slower than scalar code.
- **Vector sums out of order with other work, not at the head of the reorder buffer**: fp16 prefill 24,769 to 14,863, attention
  153,996 to 119,298, fp32 decode 131,384 to 114,777 (all x4). The elements are still added in order, as Sail does for both forms;
  the standard would let the unordered form go faster. Work waiting for a sum holds registers: with 256 vector registers instead
  of 128, fp16 prefill would take 8,715 cycles, and nothing else here would change by more than 2%. (Built on 2026-12-25, see
  "Ideas from Apple's cores": 7,711 cycles on that day's core.)
- **Second floating-point pipe**: 21% on code written for it (four tokens at once: 65,866 to 51,833), nothing elsewhere, and attention is 2.5% slower with it. What
  compilers make of a simple dot product adds into one register group, and each step waits for the one before. Kept, on the strength of one kernel.
- **int8 dot product**: 2.4 to 2.6 times faster than the best plain vector code.
- **Four data page walks**: independent random loads over 4,096 pages 343,821 to 138,589 (two walks: 194,599); embedding lookup with
  4K pages 8% faster, and two walks would do for it. The small core keeps one data walk.

Limits of these numbers: the memory model has a fixed 100-cycle latency and moves up to 32 bytes per cycle, more than many real
systems give one core. The kernels are small and synthetic, with no real model, tokenizer or data set. The verdict is a rule of
thumb: it does not separate waiting for an operand from waiting for a unit.

An AI-era research agenda (2026-12-22) proposes adaptive memory, vector and matrix execution, front-end throughput, adaptive
resources and heterogeneous cores. Ranked by what was measured here:

| Item | Evidence | Decision |
|---|---|---|
| fp16 and widening FP in the vector pipes | vector code was 2.3 to 2.8 times slower than scalar | done |
| int8 dot product (four multiplies per lane), second vector FP pipe | decode and prefill waited on arithmetic, not memory | done |
| Several page walks at once | 4K pages cost embedding lookup 30%, now 19% | done |
| Two taken branches per cycle | interpreter 14% faster, others under 0.5%; nothing for the tokenizer, which mispredicts | done |
| Tokenizer and graph mispredictions | 69% and 41% of slots | study per branch first |
| Matrix engine | int8 is far from what the vector pipes could do | after the dot product; needs a stable specification |
| Adaptive prefetch, cache bypass, replacement | nothing here is limited by bandwidth or pollution | wait for a program that shows it |
| Adaptive queue and miss limits | a larger window gained under 1% almost everywhere | wait; would save energy more than time |
| Gather and scatter at speed | not measured | add a kernel first |
| Energy per instruction | not measured | the counters below, still to build |
| Core tiers, workload classification, CXL | needs more than one core | big and small cores run together (`TIER=mixed`), and big, mid-size and small ones (`TIER=three`); the classification and CXL are not started |
| SMT | not measured | core tiers preferred |

The agenda expects decode to be limited by memory bandwidth. On this core it is not, yet: with the first items done, fp32 decode
keeps the bus only 32% busy. More would come from adding into several register groups, which is up to software.

## Ideas from Apple's cores

What is public about Apple's Firestorm and M4 cores was compared with this core on 2026-12-25. The ideas it lacked are built here one
at a time. Cycles are whole programs ([docs/baseline_cycles.txt](docs/baseline_cycles.txt)), big core unless it says otherwise.

- **Finished at rename.** An integer instruction without a destination (a nop, a hint, a direct jump, which fetch has already
  followed) no longer issues. Nor does one whose value rename knows: lui, auipc, li, the link of a jal, and an addi to one of those
  in the same group, which makes one constant of lui+addi and of auipc+addi. Rename writes two such values a group to their
  registers. The first instruction of a pair keeps its ROB entry and its register, so this is not full fusion. CoreMark 171,626 to
  170,846, string scan 303,663 to 300,600, interpreter 324,899 to 323,382, the others within 0.2%. Small core: interpreter 386,204
  to 365,539, strided loads 130,536 to 128,686. `+stats` now prints the share of committed instructions that never issued, moves
  included: 8.3% in CoreMark, 13.3% in sort.
- **Dispatch buffers.** A renamed instruction that finds its scheduler full waits in a queue in front of it instead of stopping
  rename: 32 entries each for integer, memory and vector, 16 for store data and floating point (small core 8, vector 16). The
  queue has no wake-up logic. An instruction leaves in order, and its sources are looked up in the table of ready registers as it
  does. fp32 prefill in blocks 80,912 to 62,438 cycles (small core 124,599 to 101,894), CoreMark 170,846 to 169,834; int8 decode and
  strided loads 0.9% slower, the others within 0.3%. In CoreMark the slots lost to full schedulers fall from 17.9% to 7.4%, and most
  of them come back as a lack of branch checkpoints (8.2% to 17.7%). That is where rename now waits, not what it waits for: 128
  checkpoints made CoreMark 0.6% slower and strided loads 1.2% faster. Schedulers of 16 and 24 entries behind the buffers cost
  CoreMark 4.9%, so a buffer does not replace the wake-up window, and the sizes stay. `+stats` now separates scalar registers,
  vector registers and checkpoints. The combinational loop through `ren_go` that lint used to report is gone: a buffer's room
  does not depend on the group being renamed.
- **Reorder buffer in groups, registers in a log.** The ROB held 256 instructions of 546 bits each: the whole renamed instruction
  and its status. Now an instruction keeps 30 bits. What is rare is kept once for a group of up to 4 consecutive instructions
  (287 bits): the address of the first, one exception, and the fields of one special instruction, which ends the group: a branch,
  a jump, a system instruction or a vsetvl. The registers an instruction writes are in a log with an entry (30 bits) only for those
  that write one, and a mispredicted branch cuts the log back to where its group ended. An instruction's number is its group and
  its place there, so numbers still say which of two is older. For commit, `rob` puts the 8 oldest together again. Storage, counted
  from the widths in the source: 67,456 bits for 128 groups, 512 numbers and 512 log entries, against 139,776; small core 16,352
  (32 groups, 128 log entries) against 33,920. That is 48% of the bits on both, for a window that holds more. Not counted: the
  encoding of every instruction and a vector store's queue entry, which only the commit trace of the test bench reads (19,968 and
  4,736 bits). Matrix multiply 42,975 to 38,703 cycles, random loads 56,790 to 56,486, CoreMark 169,834 to 169,657; paged loads and
  the triad 0.3% slower, the others within 0.1%. Small core: random loads 175,999 to 139,124, matrix multiply 73,101 to 68,047,
  paged loads 352,165 to 348,140, triad 429,074 to 425,878. The log is as large as the numbers, so it never fills first: with half
  as many entries matrix multiply took 40,766 and the small core's random loads 146,741. Groups of 8, and half as many of them,
  would save another 18,000 bits and made CoreMark 0.6%, strided loads 0.8% and matrix multiply 2.0% slower: a branch ends a
  group, so few groups get that long. `+stats` separates ROB groups from its log, and a `CHECK=1` build keeps every renamed instruction whole and compares it with
  what `rob` puts together.
- **Vector pipes clocked only when they work.** Each of the two vector pipes has its own valid bits, and with `GATING=1` the data
  registers of a stage are clocked only while the stage holds an operation: 4,854 registers behind 8 gates in each core. The third
  and fourth stages are clocked only for an operation of four cycles, and the crypto unit's operands are held at zero for anything
  else. In the three vector benchmarks these registers need a clock in 32% to 60% of cycles on the big core and 26% to 33% on the
  small one, in the other twelve never. Cycle counts and the retired instructions are the same with gating on and off, and the
  vector and crypto architecture tests pass on the gated builds. The second copy of the instruction record that each pipe carried
  (four of 401 bits) is removed. Power itself is unavailable; the measurements and the review are in
  [docs/pilot_report.md](docs/pilot_report.md). Apple's cores have four such pipes and this one keeps two. More were not built:
  in int8 decode and fp16 rename stops for a free vector register (68.5% and 73.5% of slots), not for a pipe, and a trial with
  256 of them in place of 128 took fp16 from 22,113 to 14,956 cycles and int8 decode from 359,601 to 354,489. One kernel would
  use a third pipe: fp32 prefill with four sums issues 8 pieces of multiply-add an iteration and takes about 4 cycles for them.
  That is a count, not a measurement of a third pipe, and the pipes are chosen by a 2-bit mask today.
- **The measured bottleneck, grown: 256 vector registers on the big core.** With 128, of which 32 hold the architectural
  registers, 96 were free for a window of 512 instructions, against 447 scalar ones. fp16 prefill 22,113 to 14,956 cycles (timed
  part 14,874 to 7,722), int8 decode 359,601 to 354,489, fp32 prefill 62,438 to 62,382, the other twelve unchanged. In fp16 rename
  still stops for a vector register in 49.2% of slots, and in int8 decode it now stops for a full vector scheduler (50.7%). Cost,
  from the widths in the source: 16,384 bits of registers and 1,152 of free list; area is unavailable. The other two cores keep
  theirs: 128 in place of 64 gave the small core 4.3% in fp16 and 6.3% in fp32 prefill and cost it 0.9% in int8 decode, and 256 in
  place of 128 gave the mid-size core 2.7% and 2.3%. Over the 27 runs of the AI table (`bench/run_ai.sh`): fp16 prefill x4 14,863
  to 7,711, the four embedding lookups 20% to 22% faster (126,349 to 98,083), fp32 decode 2.9% and 4.1% faster, and one loss:
  int8 decode with the dot product 113,057 to 128,974 (14.1% slower). There the larger window makes the prefetcher worse: L1
  prefetches 10,758 to 9,440, data cache misses 1,698 to 3,016, order violations 6 to 13. The other 17 runs move by under 1%.
- **A sum that adds to itself, a cycle sooner: tried, not merged.** Apple's cores take the addend of a multiply-add late, so that
  `acc = acc + a*b` follows itself faster than a multiply-add takes. Built as a trial: `fp_arith_pipe` multiplies in its first
  stage and adds in its second, a vector multiply-add that adds to its old destination (`vfmacc` and the like) is woken a cycle
  early for that operand, and its V1 takes the value from the fourth stage of the pipe that makes it. The chain goes from 4 cycles
  to 3. The trial passes lint, the floating-point and vector architecture tests (649 of 649), 50 random vector programs against
  Sail and the 15 benchmarks. Measured on the AI table: fp16 prefill x4 7,711 to 7,431 (3.6%), attention x4 116,527 to 115,883
  (0.6%), the other 25 runs identical. It costs about 490 registers a lane as modelled (20 lanes on the big core) and a second
  wake-up in the vector scheduler, so it is left out until it can pay. Why it does not yet: in the dot product a compiler makes
  (fp32 decode, 4.3 cycles an iteration) each `vle32.v` also waits 4 cycles for the one before it, because the loop runs
  tail-undisturbed and a load merges into its old destination; and the fp32 prefill written with four sums did not move at all,
  which fits two pipes that are already full. In the dot product both loops have to go for either to gain.

## Three sizes from one source

`rtl/common/ooo_pkg.sv` holds all three. The small core has the same pipes with width 3 instead of 6, 32 groups in its ROB instead of 128, 256
physical registers instead of 512, and schedulers, queues and predictor tables a quarter to a half the size. The mid-size core
(`TIER=mid`, 2026-12-25) is 4 wide and commits 6 a cycle: 64 groups in its ROB, 256 physical registers and 128 vector ones, load and
store queues of 64 entries, 32 branch checkpoints, schedulers of 16 to 24 entries behind dispatch buffers of 8 to 16, two page walks
at once, predictor tables half the big core's, and two taken branches a cycle as on the big one.

| Cycles, timed part | Big | Mid | Small |
|---|---|---|---|
| CoreMark | 140,536 | 164,989 | 196,137 |
| Sort | 189,006 | 195,001 | 209,322 |
| Tree search | 152,153 | 159,850 | 154,126 |
| Interpreter | 76,779 | 82,065 | 93,991 |
| Sieve | 100,368 | 104,842 | 129,292 |
| Matrix multiply | 31,847 | 48,057 | 60,370 |
| String scan | 202,900 | 241,400 | 284,215 |

Area, energy and clock speed have not been measured for any of them. All 15 programs on the three cores:
[docs/baseline.md](docs/baseline.md).

How the mid-size core got its sizes (whole programs, one size changed at a time):

- **Data TLB, 32 entries.** The first draft had 48, and paged loads took 997,312 cycles with 8,199 flushes at commit: the fill
  pointer and the read tree of `tlb` assume a power of two, so entries were lost without any error. `tlb` now stops the build for
  such a size. With 64 entries paged loads take 212,601 cycles, and 32 give the same cycles as 64 in all 15 programs.
- **Store queue, 64 entries, as on the big core.** With 32 the triad took 562,836 cycles, against 415,776 with 64 and 431,611
  with 16; 16 cost CoreMark 2.2% and the sieve 1.4%. Why 32 is worse there than 16 is not understood.
- **32 misses outstanding, as on the big core.** 16 made random loads 64% and strided loads 70% slower.
- **Two page walks.** One made paged loads 62% slower (212,603 to 344,791).
- **Two taken branches a cycle.** Without the second the interpreter is 5.0% slower (340,559 to 357,646).
- **128 vector registers.** 64 made fp16 16.2% and fp32 prefill 8.2% slower; 256 made int8 decode 2.7% and fp16 2.3% faster.
- **Not grown, though measured to help:** 64 branch checkpoints in place of 32 make strided loads 12.2%, random loads 4.8%, matrix
  multiply 1.9% and CoreMark 0.7% faster, for about 29,000 more bits of rename maps (919 bits each, from the widths in the
  source). All three cores have one checkpoint for 8 instructions of the window. Predictor tables of the big core's size make
  string scan 9.6% faster (346,172 to 312,828) and double that storage. These are the first two to grow if the mid-size core is
  to be faster.
- **No help:** 512 physical registers, and schedulers of the big core's size for integer and memory work (CoreMark 0.1%).

In tree search the mid-size core is slower than the small one (3.7% in the timed part), and in int8 decode 1.7% over the whole
program. Larger schedulers, larger predictor tables and more checkpoints do not explain the first; in the second its load queue
fills (43.6% of slots). Both are open.

## Four coherent cores

`make CORES=4` builds four cores of either size that share a 4 MiB L2 (`TIER=small` for the small ones). The L2 records which L1 data caches hold a line
and which core may write it; it takes a line back before another core writes it. One core uses the same logic with a 512 KiB L2.
A load that ran early on a line that another core has taken since runs again, so loads appear in program order. L2 hits
take 16 cycles inside a 4 MiB L2 and 10 inside a 512 KiB one. Both are guesses: neither has been laid out.

The same work on one core and on four (`run_scale.sh`, memory latency 100, cycles):

| Work | Small, one | Small, four | Speedup | Big, one | Big, four | Speedup |
|---|---|---|---|---|---|---|
| Matrix multiply, shared inputs | 264,101 | 67,845 | 3.89 | 185,780 | 47,493 | 3.91 |
| Triad over 6 MiB | 1,022,820 | 318,948 | 3.21 | 992,492 | 315,081 | 3.15 |
| Private sums, one atomic each | 114,402 | 31,356 | 3.65 | 107,655 | 27,351 | 3.94 |
| Nothing but atomics on one counter | 20,042 | 45,000 | 0.45 | 20,040 | 45,141 | 0.44 |
| A lock and its data, passed around | 21,105 | 61,371 | 0.34 | 18,103 | 60,153 | 0.30 |

The last two cannot run in parallel; they show what moving a line between cores costs: 11 cycles per atomic, 60 per locked section.

What it costs one core: under 1% on most programs, 3.0% on a 256-byte stride and 3.7% on the triad (412,889 to 428,308 cycles; small
core 1.2%). In the triad, stores wait longer for a place in the store queue. The likely reason, not separated further, is that the L2
now takes a line back from the L1 before it replaces it.

Checked by `bench/mp.c` (`run_mp.sh`): ordering patterns, atomics, locks, shared lines, accesses that cross lines, cache-block operations,
lines replaced in L2, and code written by another core. Every load, store and atomic of all four cores is also compared with one
shared model of memory. A load may return a value that was replaced in the last 64 cycles; an older one is an error. Bugs this found:
a stale load that committed in the very cycle it was found out, two cores swapping the halves of a line-crossing access for ever,
and a core that never got its turn at a contended line.

### Big and small together

`make TIER=mixed` builds two big cores (harts 0 and 1) and two small ones (2 and 3) with the same L2. Sizes live in a package, which has one value
per build, so the small cores are copies of the RTL with other names, made at build time by `make_small_copy.py`. There is one source,
and builds with one size are unchanged: their cycle counts are the same.

Cycles on four cores (`run_scale.sh`, memory latency 100):

| Work | Four small | Two and two | Four big |
|---|---|---|---|
| Matrix multiply, a quarter for each core | 67,954 | 67,378 | 47,607 |
| Matrix multiply, each free core takes the next row | 70,314 | 57,154 | 45,915 |
| Triad over 6 MiB | 317,159 | 311,769 | 319,462 |
| Private sums, one atomic each | 31,248 | 31,448 | 27,270 |
| Atomics on one counter | 45,242 | 44,781 | 43,982 |
| A lock and its data | 61,422 | 61,262 | 60,092 |

Work cut into equal parts takes as long as on four small cores, because the big ones wait. Work that is handed out as cores become free
takes 57,154 cycles; 55,553 would be the mean speed of the two clusters. Memory-bound work does not care. Whether the mix saves area or
energy is not known: neither has been measured.

### Three sizes together

`make TIER=three` builds one big core (hart 0), one mid-size (hart 1) and two small ones (2 and 3) with the same L2. The mid-size
core is a second renamed copy (`core_m`, `ooo_pkg_m`), made by `make_small_copy.py --mid`. `make mp` runs the ordering, atomic and
lock tests on it, with every load and store checked, and the regression does so with new seeds.

| Work, cycles on four cores | Four small | Two and two | One big, one mid, two small |
|---|---|---|---|
| Matrix multiply, a quarter for each core | 67,524 | 67,076 | 67,088 |
| Matrix multiply, each free core takes the next row | 69,724 | 57,038 | 57,079 |
| Triad over 6 MiB | 333,289 | 312,341 | 311,844 |
| Private sums, one atomic each | 31,086 | 31,225 | 31,399 |
| Atomics on one counter | 45,262 | 44,691 | 44,802 |
| A lock and its data | 61,470 | 60,971 | 60,946 |

All three columns were measured on 2026-12-25 with `run_scale.sh`; the table of the section above is older than that day's
changes to the cores. On this work a mid-size core in place of the second big one costs nothing that can be seen: rows handed out
as cores become free take 57,079 cycles against 57,038. Linux has not been booted on this build.

## Still to verify

- [x] Boot Linux on the CDAWG core. Linux 6.18.70 with OpenSBI 1.8.1 and a BusyBox shell boots, logs in and runs a command on both
      cores, every instruction checked against the model (first boot, with the earlier L2 and kernel): big 23,793,233 cycles (7.5 minutes to simulate), small 26,533,814 (5.5).
      Built by `linux/build_image.sh`, run by `run_linux.sh linux/image`. No change to the core was needed. Not covered: storage or network devices, long workloads, and Wally's own Buildroot image.
- [x] Programs under Linux, on both cores: `linux/stress.c` (10 self-checking tests: task switches with integer, floating-point and
      vector state, copy on write, protection faults, 2 MiB pages, pipes, code written at run time, signals, threads, files, running
      programs) and CoreMark, whose results are correct (30 iterations: big 106 ms, small 135 ms at 30 MHz; too short for a
      score, and not the bare-metal build). The model takes the privilege mode, page table base and trap targets from the core, so
      wrong traps are caught by the stress test's own checks, not by the model.
- [x] Linux on four small cores: all four come online, 36,520,851 cycles to log in and run a command, 212,949,644 instructions
      checked (25 minutes to simulate with four threads). The kernel is
      now built for several cores, which makes it longer to boot on one: big 28,704,616 cycles, small 32,456,740. With the earlier kernel the
      big core takes 24,701,371, 3.8% more than before the L2 was shared; with the new kernel the earlier RTL takes 30,602,970.
      All 10 stress tests pass on the four small cores: 62,193,966 cycles and 354,581,089 instructions with the boot, 33 minutes to
      simulate. Not tried: Linux on four big ones.
- [x] Linux on two big and two small cores: all 10 stress tests and CoreMark pass, 77,710,934 cycles and 459,760,029 instructions
      with the boot, about an hour to simulate. The device tree gives the small cores 804/1024 of a big one's speed, from CoreMark
      under Linux on each, and Linux reports those values. With two CoreMark tasks
      started together, one began on a small core and was moved to a big one, and the other ran on a big one (one run, 115 and 101 ms).
      The first run stopped on an SC that the checking model called wrong. The model was: it dropped the reservation on every trap, which
      MRET is not required to do, and OpenSBI's handler had interrupted the pair. `bench/mp.c` now tests that case by itself.
- [ ] Linux on the three sizes together (`TIER=three`). It needs a device tree with three kinds of core; only `run_mp.sh` and
      `run_scale.sh` have run on that build.
- [ ] Run CVW's full `regression-wally`. It tests the stock Wally core, not CDAWG, and is needed because this branch changes
      `src/cvw.sv`, `src/ifu/bpred/` and `config/derivlist.txt`. The script calls `os.sched_getaffinity`, which macOS lacks.

## Still to build: energy counters

- [ ] Count energy events in the simulator (register reads and writes, scheduler wake-ups, cache, TLB and predictor reads,
      arithmetic operations, wrong-path work) and report relative energy per instruction beside cycles for every benchmark. Push to
      `main` once it passes the tests. Needs no EDA tool; see [EDA.md](EDA.md).

## Still to build: more clock gating

Groups, sizes and measurements are in [docs/pilot_report.md](docs/pilot_report.md). All off by default, as the pilot is.

- [x] Gate group 2, the vector pipe data with crypto, whose operands are isolated too (2026-12-25, see "Ideas from Apple's cores").
      The second copy of the instruction record that the vector pipes held, about 3,200 registers, went with it.
- [ ] Gate group 1: the L2 response pipe (4,680 registers). The simplest: it works the same way as the pilot.
- [ ] Trim the instruction records before gating groups 3 to 5. Each instruction carries a 400-bit record (`uop_t`) down every pipe,
      including fields that later stages may not need. Removing them saves area too.
- [ ] Then gate groups 3 to 5: instruction records in the vector pipes, scalar floating-point pipes, multiply and memory records.

## Still to build: performance

Slots are dispatch slots lost, from `+stats` on the big core at latency 100, over whole programs including start-up. They are the most a
fix could recover, not a forecast. Best first; none is started.

- [ ] Fetch lines for stores early. Only the oldest waiting store asks for its line. Let the next few ask too, and consider merging
      neighbouring stores. The triad loses 52% of slots to a full store queue while the memory bus is 30% busy. Small change.
- [ ] Study each branch: which ones mispredict, and how long each takes to resolve. Mispredictions take about 70% of slots in sort, 66% in the
      interpreter, 62% in string scan, 31% in the sieve and 19% in CoreMark. One costs about 65 cycles in the interpreter and 11 in sort
      (slots lost divided by mispredictions), so they need different fixes. The study decides between the next two.
- [ ] Resolve branches sooner: run the instructions a branch depends on first. Aimed at the interpreter.
- [ ] Turn short forward branches into conditional instructions inside the core. Aimed at sort, whose data is random. Measure with care:
      letting the compiler use Zicond made string scan 6% slower and the interpreter 4% slower, and left sort unchanged.
- [x] 256 vector registers instead of 128 on the big core (2026-12-25, see "Ideas from Apple's cores").
- [ ] Sum vectors in any order where the standard allows it (`vfredusum`).
- [ ] Hold more work during cache misses by setting aside instructions that wait on one, instead of a bigger window. Random, paged and
      strided loads lose 70%, 81% and 73% of slots to branch checkpoints, which are full because the oldest load waits. Large change.
      128 checkpoints gained strided loads only 1.2% (measured before the ROB was grouped, when the other two waited on the ROB).

- [ ] Let a vector load start before its old destination is ready: it is needed only when the data is merged. Under the
      tail-undisturbed policy, which compilers set for a whole reduction loop, every load of a dot product waits 4 cycles for the
      load before it. Then merge the late addend of the multiply-add (see "Ideas from Apple's cores"): together they should take
      the dot product from 4.3 cycles an iteration towards 3 (estimate).
- [ ] int8 decode with the dot product lost 14% to the 256 vector registers: find out why the stride prefetcher does worse with
      the larger window.
- [ ] Find out why a store queue of 32 entries is slower on the triad than one of 16 or 64 (mid-size core: 562,836 cycles against
      431,611 and 415,776), and why the mid-size core trails the small one in tree search.

Needed to judge these:

- [ ] Estimate clock speed and area with open-source tools ([EDA.md](EDA.md)). Only work per cycle has been measured, and a gain there is a
      loss if it slows the clock by more.
- [ ] Add a few larger programs. The benchmarks are small, and tuning to them may not carry over.

Not planned, on the evidence above: 8-wide, a micro-op cache, value prediction, bigger schedulers and simple memory renaming.

## Order of work

1. Done: boot Linux. (Address translation, PMP, a PLIC model and the privileged tests are done.)
2. Early line fetch for stores and the branch study, then the rest of "Still to build: performance". More fusion (pairs with the same
   destination, compare-branch). (Move elimination, load-address
   fusion, two taken branches per cycle and the AI table's first items are done; 8-wide and a micro-op cache wait for a program that needs them.)
3. Vector: strided and indexed memory at speed, divide and square root. (The rest runs in two 128-bit out-of-order pipes.)
4. (Done: the hypervisor, pointer masking, state enables and counter overflow.)
5. (Done: an L2 shared by 4 coherent cores, of two or three sizes together.) Next: a cache between L1D and L2, ECC, and Linux on four big cores.
6. Stack-pointer tracking, data-dependent prefetcher with a constant-time switch.
7. Matrix, once VME has stable text. Zicfilp and Zicfiss can go in at any point.
