# CDAWG target specification and status

The target is the "P870+" v2.0 feature list. This page compares it with the RTL as of 2026-12-26.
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
| 6 ALU, 2 branch | 5 ALU on the big core, 4 on the other two; 2 of them branch | part |
| Scalar F, D, Zfh, Zfa | 2 FMA pipes (4 cycles; a sum that adds to itself follows itself after 2), 1 divide/square root | done |
| 4 x 256-bit vector lanes, vector crypto | all instructions, 128-bit registers, 2 x 128-bit pipes out of order; uncommon ones one element per cycle | part |

## Memory

| Target | Now | Status |
|---|---|---|
| 3 load + 1 store address | 2 load + 1 store address, 2 store data; a third load pipe was measured and waits for the prefetcher (see "Wider, and what was built instead") | part |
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

- Branchy code (sort, tree search, string scan) loses about half its slots to mispredicted paths and the refill
  after them, and 20 to 40% to fetch bandwidth. The instruction cache costs almost nothing in any of them. The interpreter was one
  of these until 2026-12-26: its indirect jumps were mispredicted because half of their predictor was never used.
- Floating-point loops waited on a full ROB and CoreMark on its schedulers. Since the dispatch buffers and the grouped ROB (below),
  both waited mostly on branch checkpoints: 25% of matrix multiply's slots and 20% of CoreMark's.
- Since 2026-12-25 ("Wider, and what was built instead") matrix multiply commits in 94% of its slots, at 5.3 instructions a cycle.
  CoreMark still stops for a checkpoint in 18% of its slots, and more checkpoints do not help it: its branches wait for loads. The
  triad stops for the store queue in 16% (it was 54%). Random, strided and paged loads stop for a full ROB (70%, 76% and 83%)
  while the oldest load waits, and the interpreter commits in 75% of its slots.

What each change bought:

- Waking a load's dependents before the hit is confirmed: CoreMark 182,797 to 163,707 cycles.
- One queue per port, 24 entries for integer and 32 for memory: 159,412 cycles, and select logic 21 levels deep instead of 44.
- Predicting indirect jumps from the path taken: interpreter 350,919 to 91,639 cycles.
- Fetching both halves of a line when the lower has no taken branch: sieve 133,041 to 103,815 cycles, CoreMark 159,745 to
  154,439.
- Direction tables of 512 / 1,024 / 2,048 entries: string scan 261,625 / 238,987 / 219,147 cycles, little change elsewhere.
  1,024 was used until 2026-12-25; the big core now has 2,048.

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
limits the program. Big core, cycles, measured again on 2026-12-26 after the changes listed under "Ideas from Apple's cores" and
"Wider, and what was built instead":

| Kernel | Scalar | Vector | Vector x4 | Limited by (best vector version, else scalar) |
|---|---|---|---|---|
| Prefill, int8 | 388,504 | 206,936 | 55,453; 21,584 with dot product | with dot product, branch prediction: 39% of slots |
| Prefill, fp16 | 55,606 | 16,517 | 7,384 | vector registers: rename stops for one in 44% of slots |
| Prefill, fp32, four tokens at once | 243,809 | - | 33,358 | by count, the two floating-point pipes: 8 pieces of multiply-add an iteration |
| Decode, int8, 768 KiB | 1,152,177 | 745,433 | 250,854; 83,035 with dot product | a full vector scheduler (37% of slots), load queue (14%); memory bus 45% busy |
| Decode, fp32, 768 KiB | 370,921 | 109,748 | 82,374 | a full vector scheduler (33%), load queue (20%); memory bus 45% busy |
| Attention over KV cache | 297,660 | 103,796 | 109,682 | the plain vector version: a full ROB (18% of slots); memory bus 33% busy |
| Embedding lookup | 303,556 | 91,160 | 79,295 | a full ROB (45% of slots); 6 reads in flight, 32 possible |
| Embedding lookup, 4K pages | 343,542 | 111,488 | 98,360 | address translation: a page walk is under way 73% of the time, and the ROB is full in 55% of slots |
| Tokenizer | 258,074 | - | - | branch prediction: 76% of slots |
| Graph search | 1,631,962 | - | - | branch prediction (59% of slots), then a full ROB (16%) |

Against the core of 2026-12-23: embedding lookup 144,076 to 98,083, fp32 prefill 51,833 to 33,301, fp16 prefill 14,863 to 7,711,
attention 121,344 to 116,527, int8 decode 258,941 to 250,822; int8 decode with the dot product is slower, 107,456 to 128,974
(see the vector registers under "Ideas from Apple's cores"). Against the table before "Wider, and what was built instead": the scalar
kernels that sum into one register take half the time (fp16 prefill 108,031 to 55,600, fp32 decode 739,187 to 371,062, attention
498,915 to 303,588), scalar int8 prefill and decode are 11% and 13% faster with the fifth ALU, the tokenizer and graph search 3%;
fp16 prefill x4 7,711 to 7,384, attention x4 116,527 to 112,224, fp32 decode x4 1.8% slower, the other vector runs within 0.4%.
Then the vector loads that no longer wait for their old destination (the last item built there): fp16 prefill vector 32,809 to
16,517, fp32 decode vector 210,191 to 109,748 and x4 118,142 to 82,374, int8 decode with the dot product 128,780 to 83,035,
attention vector 149,812 to 103,796; the other 22 runs identical. The three changes of 2026-12-26 (the last items there): the embedding
lookups 6% to 19% faster, scalar attention and x4 2%, graph search 6%, the other 18 runs within 0.1%.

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
  rename: 32 entries each for integer, memory and vector, 16 for store data (32 since 2026-12-26) and floating point (small core 8,
  vector 16). The
  queue has no wake-up logic. An instruction leaves in order, and its sources are looked up in the table of ready registers as it
  does. fp32 prefill in blocks 80,912 to 62,438 cycles (small core 124,599 to 101,894), CoreMark 170,846 to 169,834; fp32 decode and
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
  in fp32 decode and fp16 rename stops for a free vector register (68.5% and 73.5% of slots), not for a pipe, and a trial with
  256 of them in place of 128 took fp16 from 22,113 to 14,956 cycles and fp32 decode from 359,601 to 354,489. One kernel would
  use a third pipe: fp32 prefill with four sums issues 8 pieces of multiply-add an iteration and takes about 4 cycles for them.
  That is a count, not a measurement of a third pipe, and the pipes are chosen by a 2-bit mask today.
- **The measured bottleneck, grown: 256 vector registers on the big core.** With 128, of which 32 hold the architectural
  registers, 96 were free for a window of 512 instructions, against 447 scalar ones. fp16 prefill 22,113 to 14,956 cycles (timed
  part 14,874 to 7,722), fp32 decode 359,601 to 354,489, fp32 prefill 62,438 to 62,382, the other twelve unchanged. In fp16 rename
  still stops for a vector register in 49.2% of slots, and in fp32 decode it now stops for a full vector scheduler (50.7%). Cost,
  from the widths in the source: 16,384 bits of registers and 1,152 of free list; area is unavailable. The other two cores keep
  theirs: 128 in place of 64 gave the small core 4.3% in fp16 and 6.3% in fp32 prefill and cost it 0.9% in fp32 decode, and 256 in
  place of 128 gave the mid-size core 2.7% and 2.3%. Over the 27 runs of the AI table (`bench/run_ai.sh`): fp16 prefill x4 14,863
  to 7,711, the four embedding lookups 20% to 22% faster (126,349 to 98,083), fp32 decode 2.9% and 4.1% faster, and one loss:
  int8 decode with the dot product 113,057 to 128,974 (14.1% slower). There the larger window makes the prefetcher worse: L1
  prefetches 10,758 to 9,440, data cache misses 1,698 to 3,016, order violations 6 to 13. The other 17 runs move by under 1%.
- **A sum that adds to itself, sooner.** Apple's cores take the addend of a multiply-add late, so that `acc = acc + a*b` follows
  itself faster than a multiply-add takes. A first trial took the chain from 4 cycles to 3 for vector multiply-adds only, gained
  3.6% in one kernel and was left out. Built since with a chain of 2 cycles, for scalar sums too: see the next section.

## Wider, and what was built instead

Asked on 2026-12-25: would wider decode, more ALUs or bigger caches raise the work done per cycle? Each was built as a trial and
run on the 15 benchmarks, and what paid was built. Cycles are whole programs on the big core unless it says otherwise. Clock
speed, area and energy are unavailable, so a gain here is a gain in cycles only.

Built, each measured on top of the one before:

- **A checkpoint is returned when its branch has executed.** It used to be returned when the branch committed, so one load that
  missed at the head of the reorder buffer held all 64. `rename` now marks a checkpoint when its branch executes and returns the
  marked ones at the head of the ring: no recovery can want them any more. 64 checkpoints then do what 128 or 256 did in a trial
  (the same cycles in all 15 programs): matrix multiply 38,703 to 36,794, strided loads 59,125 to 58,429, paged loads 152,192 to
  151,742. CoreMark is 0.7% slower (169,657 to 170,874): the window is deeper, and order violations go from 129 to 194. With
  early return 32 checkpoints cost CoreMark 6.4% and 16 cost it 15.2%, so the 64 stay. Cost: one register a checkpoint.
- **Stores ask for their lines early.** Only the oldest committed store asked for the line it writes, and a line takes as long as
  any miss, so stores to one new line after another filled the store queue behind it. A pointer now walks the queue from that
  store to the youngest, one store a cycle, and asks for each line this core may not write yet, as a prefetch does and within a
  prefetch's limits. Triad 430,857 to 280,744, fp32 decode 354,489 to 243,883, fp32 prefill in blocks 62,382 to 47,900, chained
  loads 2,465,991 to 2,250,346, matrix multiply 36,794 to 34,148, fp16 prefill 14,956 to 13,964, paged loads 151,742 to 147,512,
  CoreMark 170,874 to 169,967; the sieve 0.4% slower. In the three AI programs the gain is in filling the arrays, not in the
  timed kernel (fp32 decode 116,092 to 118,142 there). Cost: one more lookup port of the L1 data cache and a 7-bit pointer.
  `+stats` counts these requests with the L1 prefetches.
- **A sum follows itself after 2 cycles, not 4.** `fp_arith_pipe` multiplies in its first stage, adds in its second and rounds in
  its third, so the addend is needed a cycle after the factors, and the fourth stage of one operation can feed the second stage
  of the next. The scheduler wakes an operation for its addend alone when the operation that writes it reads its operands, two
  cycles before the usual wake-up, and the pipe takes the addend from the other's result. Scalar: the third source of fmadd,
  fmsub, fnmsub and fnmadd, and the second of fadd and fsub; decode swaps the sources of `fadd rd, rd, rs`, which adds the same.
  Vector: the old destination of `vfmacc` and the like, the widening ones too. Matrix multiply 34,148 to 28,891, fp16 prefill
  13,964 to 13,412. On the AI table the scalar kernels that sum into one register take half the time: fp16 prefill 108,031 to
  55,601, fp32 decode 739,187 to 371,046, attention 498,915 to 303,555; fp16 prefill x4 7,711 to 7,384 and attention x4 116,527
  to 112,224. The vector dot products that a compiler makes did not move: there each load still waited 4 cycles for the load
  before it (the last item of this list removes that). Cost: 489 more registers in each copy of the pipe (734 to 1,223: the product
  crosses a stage where the operands did; 20 copies in the big core, 12 in the small one), a second wake-up bus for one operand
  in the floating-point and vector schedulers, and a 64-bit register for each scalar pipe. The addend's path into the adder
  now starts at another pipe's result register; whether that fits a cycle is not known. `tb/fpsum.c` (`run_directed.sh`, in the
  smoke check and the regression) chains these sums in the orders the pipes can meet them, the scalar ones under the checking
  model and the vector ones against the scalar results and flags. Two faults put into the forwards on purpose were both caught
  by it.
- **A fifth ALU on the big core.** CoreMark 169,967 to 165,332, the sieve 101,256 to 94,391, the triad 280,744 to 269,173, string
  scan 300,632 to 295,479, matrix multiply 28,891 to 28,495, sort 203,940 to 201,445, the interpreter 323,361 to 319,727; strided
  loads 0.5% slower. It is the pipe and not its scheduler: with schedulers of 20 entries, 120 in all as before, CoreMark takes
  165,709. A sixth ALU gives about the same in total and no more (CoreMark 165,276, string scan 285,731, but the sieve 96,147
  and the interpreter 324,527), so there are five. The number of ALUs is now a size of each core in `ooo_pkg`, and the other two
  cores keep four.
- **Direction tables of 2,048 entries on the big core**, in place of 1,024: string scan 295,479 to 270,454, sort 201,445 to
  199,226, tree search 242,653 to 241,078; the sieve 0.3% slower. This reverses the choice recorded under "What the measurements
  say". The gain is still nearly all in one program and the tables' storage doubles; it is in because nothing else tried
  touches the mispredictions that cost that program half its slots. One line of `ooo_pkg` takes it back.
- **A vector load does not wait for its old destination.** A compiler sets the tail-undisturbed policy for a whole reduction
  loop, so each `vle32.v` in a dot product may have to keep part of the register it writes, and it used to wait for that
  register: 4 cycles after the load before it. Nearly always the load fills the register and keeps nothing. It now starts as
  soon as its address, length and mask are there. One that does keep bytes, and finds the register not written yet, sleeps in
  the load queue until it is (`lsu`, `L_OLDW`) and runs again. A table of 64 bits by PC remembers which loads kept bytes;
  those wait as before, but are woken when the load that writes the register reads its own registers, so they follow it after
  2 cycles and not 4. The compiler's fp32 dot product goes from 4.3 cycles an iteration to 2.15 (measured with the loop
  alone). On the AI table: fp16 prefill vector 32,809 to 16,517, fp32 decode vector 210,191 to 109,748 and x4 118,142 to
  82,374, int8 decode with the dot product 128,780 to 83,035, attention vector 149,812 to 103,796, the other 22 runs
  identical. Of the 15 benchmarks only fp32 decode moves: 243,970 to 208,199 (mid-size 257,496 to 219,861, small 278,041 to
  265,621). On the big core its slots lost to a full vector scheduler fall from 52% to 33% of a measured region that is itself
  30% shorter (`+stats`); the load queue (16% to 20%) and the wrong path (18% to 26%) take the larger shares of what is left.
  A trial with the sleep in the load queue but without the table made fp16 prefill vector 22% slower (40,133): its loads fill
  half a register, and each took the slow way. Cost: the 64-bit table, a second wake-up bus in the memory scheduler, one more
  state in the load queue and three reads of the register-ready bits, two of them in the address stage; whether those fit a
  cycle is not known. `tb/vkeep.c` (`run_directed.sh`, with `tb/fpsum.c`) loads into registers that are still being computed,
  with every width, group size, policy, mask and length, and compares every byte. Three faults put in on purpose were caught
  by it: never waiting, waiting one cycle too short, and never waking. It also found a fault that was there before: a masked
  load of no elements under the tail-agnostic policy filled its destination with ones, where nothing may be written. That is
  corrected.
- **A load is sent when the data it waits for is issued.** A load that finds an older store to its address, but not yet the store's
  data, sleeps in the load queue. It used to be woken once the data was written. Now the store-data scheduler tells the load
  queue which store it issues, and the load is sent at once and meets the data where it looks for it, 2 cycles sooner. The
  dispatch buffer in front of that scheduler is twice as long as well (32 entries, 16 on the mid-size core): in the embedding
  lookups it was full in 51% to 76% of slots, because each sum is stored and loaded again. Embedding lookup 97,993 to 79,295 (x4), 98,214
  to 91,160 (vector) and 363,355 to 303,556 (scalar), much the same with 4K pages, attention x4 112,224 to 109,682; CoreMark
  0.1% and sort 0.2% slower. Mid-size core: 0.2% to 2.1% faster on the same kernels; small core, which keeps its buffer of 8:
  up to 3.1%. Cost: one bit for each store, and a choice of the awaited store's bit in each load queue entry, in front of the
  replay picker; whether that fits a cycle is not known.
- **The indirect-jump predictor uses its second table.** It has two, indexed with 16 and with 64 bits of the path taken, and a miss
  claimed an entry in the long one only when the short one had the jump. Two places of a program that take turns in one entry of
  the short table push each other out, neither ever hits, and nothing reached the long one. A miss now claims an entry in both.
  Interpreter 319,727 to 90,026 (mid-size 340,554 to 101,829, small 365,378 to 134,044), mispredictions 3,271 to 90; nothing else
  in the benchmarks jumps indirectly often enough to change. As that is one program, a small stack machine was run as well, four
  programs with a switch and with threaded code: all eight are 6% to 57% faster. Other shapes were compared in a model of the predictor:
  with 24 and 64 bits, or three tables, it mispredicts less, but 24 and 64 bits built into the core came out within 2.5% either way, so 16 and 64
  stay. Cost: none; one more write a miss.
- **A fetch queue of 128 blocks on the big core**, in place of 64: with more checkpoints and a deeper window behind it, the queue filled and
  fetch stopped (28% of slots in graph search, 80% in strided loads). Graph search 1,739,284 to 1,631,962, strided loads 58,569
  to 56,671, the others within 0.1%. An earlier trial, before checkpoints were returned early, had found nothing. The slots that
  fetch lost are now lost to a full ROB. Cost: 64 more entries of branch history, return-stack pointer and return address.

All of it together (cycles, whole programs; [docs/baseline.md](docs/baseline.md) has the three cores in full):

| Program | Big, before | Big, now | Change | Mid-size | Small |
|---|---|---|---|---|---|
| fp32 decode | 354,489 | 208,199 | -41.3% | -40.9% | -27.5% |
| fp16 prefill | 14,956 | 13,411 | -10.3% | -4.6% | -1.2% |
| fp32 prefill in blocks | 62,382 | 47,911 | -23.2% | -15.3% | -9.3% |
| CoreMark | 169,657 | 165,545 | -2.4% | -0.5% | -0.2% |
| Interpreter | 323,361 | 90,026 | -72.2% | -70.1% | -63.3% |
| Matrix multiply | 38,703 | 28,586 | -26.1% | -28.3% | -22.8% |
| Chained loads | 2,465,991 | 2,250,743 | -8.7% | -8.8% | -7.6% |
| Paged loads | 152,192 | 146,183 | -3.9% | -3.0% | -1.3% |
| Random loads | 56,486 | 56,296 | -0.3% | -5.0% | -6.5% |
| Strided loads | 59,125 | 56,671 | -4.2% | -12.4% | -12.2% |
| Triad | 430,857 | 269,173 | -37.5% | -15.8% | +3.2% |
| Sieve | 100,891 | 94,678 | -6.2% | -1.6% | 0.0% |
| Sort | 203,970 | 199,676 | -2.1% | 0.0% | -0.1% |
| String scan | 300,632 | 270,454 | -10.0% | 0.0% | 0.0% |
| Tree search | 242,971 | 241,078 | -0.8% | -0.1% | 0.0% |

The one loss is the small core's triad (425,878 to 439,534). It comes from the early lines: without them the small core takes
425,878 again. With them its L1 misses fall from 17,466 to 1,284, but its L2 misses rise from 2,592 to 3,400 and rename stops for
the store queue in 4.4% of slots in place of 1.5%. Why the L2 misses more is not known. The small core commits in 92% of its
slots in this program, so there was little to gain. In CoreMark on the big core order violations end at 87 (129 before).

On four cores (`run_scale.sh` before and after on the same day; the table under "Three sizes together" has the new numbers): the
triad is 6.1% faster on four small cores (333,289 to 313,114), 5.2% on two big and two small (312,341 to 296,208) and 2.3% on
the three sizes (311,844 to 304,547). Rows of a matrix handed out as cores become free take 51,381 cycles on two and two
(57,038 before) and 55,434 on the three sizes (57,079), because the big cores are faster. The private sums with one atomic each
are 2.3% to 2.9% slower on all three builds (31,086 to 31,865 on four small cores); one small core alone is 0.1% slower there.
Which change does it was not separated. Atomics on one counter, the lock and the matrix in quarters are within 1%. One big core
alone does the triad in 585,890 cycles in place of 997,209, so four cores are 1.98 times as fast as one there and no longer
3.19: both are limited by memory. `make mp` passes on the three builds. Four big cores were not measured again.

Measured and not built:

- **8-wide** (decode, rename and dispatch of 8 a cycle, on top of the first three changes): the sieve 4.8% faster, fp16 prefill
  1.3%, strided loads 1.0%, sort 0.9%, CoreMark 0.3%; the interpreter 1.2% slower, tree search 1.1%, string scan and the triad
  0.7%. Nothing here waits for rename's width.
- **A third load pipe** (on top of the first three): CoreMark 2.9% faster (169,967 to 165,102; with the fifth ALU the two add
  up, 160,416), the interpreter 0.6%, sort 0.3%. But fp32 decode is 28% slower (243,883 to 311,704), the triad 1.5% and matrix
  multiply 0.6%. In fp32 decode the L1 prefetcher loses its way. It learns a stride for each load instruction, a vector load of
  four registers is four loads of one instruction, and with three pipes more of them train the table in one cycle: prefetches
  10,408 to 5,731, misses 2,035 to 6,717. Two repairs of the training were tried with two pipes, and both made it worse (fp32
  decode 48% and 62% slower, prefetches 2,788 and 963): the first let the second load of a cycle see what the first had taught
  the table, the second also asked for each line once only. So the prefetcher as it stands depends on asking for a line more
  than once and on the order it is trained in, by accident. Until it is rebuilt on purpose a third load pipe is not worth its
  cache port. Two places that assumed two load pipes are corrected (one gave a third pipe's turn to try again to the first, whose
  load then waited: paged loads 11.6% slower), so the trial is now one constant.
- **L1 caches of 64 KiB** (16 ways in place of 8, both caches, on the core before these changes): strided loads 0.9% faster and
  nothing else; fp32 decode 5.3% slower, paged loads and the triad 4.2%. Why they are slower was not looked into: nothing here
  misses for lack of room in an L1.
- **A window twice as large** (256 groups, 1,024 registers, 256 loads, 128 stores, 128 checkpoints, on top of the first two):
  the sieve 3.8% faster, the triad 3.2%, matrix multiply 2.2%; fp32 decode 4.4% slower; the other eleven within 0.5%.

## Three sizes from one source

`rtl/common/ooo_pkg.sv` holds all three. The small core has the same pipes, less the big core's fifth ALU, with width 3 instead
of 6, 32 groups in its ROB instead of 128, 256 physical registers instead of 512, and schedulers, queues and predictor tables a quarter to a half the size. The mid-size core
(`TIER=mid`, 2026-12-25) is 4 wide and commits 6 a cycle: 64 groups in its ROB, 256 physical registers and 128 vector ones, load and
store queues of 64 entries, 32 branch checkpoints, schedulers of 16 to 24 entries behind dispatch buffers of 8 to 16, two page walks
at once, predictor tables half the big core's, and two taken branches a cycle as on the big one.

| Cycles, timed part | Big | Mid | Small |
|---|---|---|---|
| CoreMark | 137,017 | 164,386 | 196,119 |
| Sort | 184,717 | 195,001 | 209,319 |
| Tree search | 150,962 | 159,820 | 154,112 |
| Interpreter | 34,892 | 40,689 | 53,423 |
| Sieve | 94,171 | 103,194 | 129,281 |
| Matrix multiply | 24,346 | 34,740 | 46,157 |
| String scan | 170,942 | 241,402 | 284,217 |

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
- **Two taken branches a cycle.** Without the second the interpreter is 5.0% slower (340,559 to 357,646, before its jumps were
  predicted).
- **128 vector registers.** 64 made fp16 16.2% and fp32 prefill 8.2% slower; 256 made fp32 decode 2.7% and fp16 2.3% faster.
- **Not grown, though measured to help:** 64 branch checkpoints in place of 32 make strided loads 12.2%, random loads 4.8%, matrix
  multiply 1.9% and CoreMark 0.7% faster, for about 29,000 more bits of rename maps (919 bits each, from the widths in the
  source). All three cores have one checkpoint for 8 instructions of the window. Predictor tables of the big core's size make
  string scan 9.6% faster (346,172 to 312,828) and double that storage. These are the first two to grow if the mid-size core is
  to be faster.
- **No help:** 512 physical registers, and schedulers of the big core's size for integer and memory work (CoreMark 0.1%).

In tree search the mid-size core is slower than the small one (3.7% in the timed part), and in fp32 decode 1.7% over the whole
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
| Matrix multiply, a quarter for each core | 67,637 | 67,101 | 67,098 |
| Matrix multiply, each free core takes the next row | 69,711 | 51,381 | 55,434 |
| Triad over 6 MiB | 313,114 | 296,208 | 304,547 |
| Private sums, one atomic each | 31,865 | 32,124 | 32,127 |
| Atomics on one counter | 45,378 | 44,713 | 45,238 |
| A lock and its data | 61,011 | 60,951 | 60,810 |

All three columns were measured on 2026-12-25 with `run_scale.sh`, after the changes under "Wider, and what was built instead";
the tables of the two sections above are older than that day's changes to the cores. A mid-size core in place of the second big
one now costs 7.9% where rows are handed out as cores become free (55,434 cycles against 51,381), and 2.8% in the triad. Before
those changes it cost nothing that could be seen (57,079 against 57,038). One big core alone now does that work in 146,316
cycles in place of 170,876; the mid-size core alone was not measured on it. Linux has not been booted on this build.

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

- [x] Fetch lines for stores early (2026-12-25, see "Wider, and what was built instead"). The triad lost 52% of slots to a full
      store queue and now loses 16%. Merging neighbouring stores is not done.
- [x] Study each branch: which ones mispredict, and how long each takes to resolve (2026-12-26). The interpreter's were indirect jumps, and
      are gone. For the rest there is no cheap gain left. Of the mispredictions in sort none is a short forward branch, in string scan
      26% are, in CoreMark and the tokenizer 2%, so turning those into conditional instructions is not worth building. A model of the
      direction predictor, trained 40 branches late as in the core, mispredicts 10% less in string scan with tables four times as
      large or with 12 tables, and no less elsewhere; a corrector on top of it (bias, local history, loop count) saves 8% to 9% in tree
      search and the sieve and nothing in sort or the tokenizer. A misprediction costs about 4 cycles to refill and 6 to 27 on the
      wrong path.
- [x] 256 vector registers instead of 128 on the big core (2026-12-25, see "Ideas from Apple's cores").
- [ ] Sum vectors in any order where the standard allows it (`vfredusum`).
- [ ] `+stats` counts each piece of a vector instruction when it is dispatched, and the instruction once when it commits. In vector
      code part of the committed work is therefore printed as "wrong path". To be corrected with the next change to the RTL.
- [ ] Hold more work during cache misses by setting aside instructions that wait on one, instead of a bigger window. Random and
      paged loads lose 52% and 76% of slots to a full ROB because the oldest load waits. Large change. (They lost 70% and 81% to
      branch checkpoints until a checkpoint was returned when its branch had executed, on 2026-12-25; that gained strided loads
      1.2%. Strided loads then lost 80% of slots with nothing to rename, because the fetch queue was full; with a longer one they
      lose 76% to a full ROB.)
- [x] Let a vector load start before its old destination is ready (2026-12-25, see "Wider, and what was built instead").
- [ ] The same for the vector pipes. Under the tail-undisturbed policy an operation that writes its whole register still waits
      for the old one: a loop of two loads and a `vfmul` takes 4.0 cycles an iteration, and 2.15 with `vfmacc` in its place,
      whose wait is real (measured with the loop alone). The pipe would have to know, when it is woken, that the length is the
      whole register.
- [ ] `vfadd.vv v1, v1, v2` follows itself after 4 cycles: of the vector operations only the multiply-adds take their sum
      late (measured: 8,003 cycles for 2,000 of them, 4,004 for `vfmacc`).
- [ ] Rebuild the L1 stride prefetcher's training on purpose. int8 decode with the dot product lost 14% to the 256 vector
      registers, and fp32 decode loses 28% to a third load pipe: in both, more loads of one instruction train the table in one
      cycle. Two simple repairs made it worse ("Wider, and what was built instead"). To try: train in program order, and keep a
      line that could not be asked for until it can.
- [ ] Then a third load pipe: CoreMark 2.9% faster in the trial, 5.6% together with the fifth ALU.
- [ ] Find out why a store queue of 32 entries is slower on the triad than one of 16 or 64 (mid-size core: 562,836 cycles against
      431,611 and 415,776), and why the mid-size core trails the small one in tree search.

Needed to judge these:

- [ ] Estimate clock speed and area with open-source tools ([EDA.md](EDA.md)). Only work per cycle has been measured, and a gain there is a
      loss if it slows the clock by more.
- [ ] Add a few larger programs. The benchmarks are small, and tuning to them may not carry over.

Not planned, on the evidence above: 8-wide (measured as a build on 2026-12-25), a sixth ALU, larger L1 caches, a larger window, a
micro-op cache, value prediction, bigger schedulers and simple memory renaming.

## Order of work

1. Done: boot Linux. (Address translation, PMP, a PLIC model and the privileged tests are done.)
2. The prefetchers and the third load pipe, then the rest of "Still to build: performance". More fusion (pairs with the same destination,
   compare-branch). (Move elimination, load-address fusion, two taken branches per cycle, the AI table's first items, early
   lines for stores, the fifth ALU, the sum that follows itself after 2 cycles, the vector load that does not wait for its
   old destination and the branch study are done; 8-wide and a micro-op cache wait for a program that needs them.)
3. Vector: strided and indexed memory at speed, divide and square root. (The rest runs in two 128-bit out-of-order pipes.)
4. (Done: the hypervisor, pointer masking, state enables and counter overflow.)
5. (Done: an L2 shared by 4 coherent cores, of two or three sizes together.) Next: a cache between L1D and L2, ECC, and Linux on four big cores.
6. Stack-pointer tracking, data-dependent prefetcher with a constant-time switch.
7. Matrix, once VME has stable text. Zicfilp and Zicfiss can go in at any point.
