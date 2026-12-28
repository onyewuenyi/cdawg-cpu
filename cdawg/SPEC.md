# CDAWG target specification and status

The target is the "P870+" v2.0 feature list. This page compares it with the RTL as of 2026-12-26.
Status: **done**, **part** (exists, smaller or simpler than the target), **todo**, **blocked** (no stable definition or tools).

## Core

| Target | Now | Status |
|---|---|---|
| 48-byte fetch, 8-wide decode/rename | up to 64-byte, 8-wide (mid-size core 6, small core 4) | done |
| 8-wide retire | 8-wide | done |
| 384-entry fused ROB (1,536 only if every entry holds four instructions) | 128 groups of up to 4 instructions (512 only if every group is full), the registers they write in a separate log | part |
| 8-table TAGE, 2,048 BTB, 64 RAS, 4K indirect predictor | 6 tables, 4,096 BTB and 64 for a fifth branch in a block, 32 RAS, 1,024-entry indirect predictor | part |
| 2K-op micro-op cache, loop streaming | - | todo |
| Fusion: lui+addi, auipc+jalr, load/store pairs, compare-branch | a load absorbs the add, addi or shift-and-add before it; lui+addi and auipc+addi become one constant at rename, so a jalr or load after them does not wait; two neighbouring stores share an address operation | part |
| Move and zero elimination, stack-pointer tracking | moves and zeroing, integer, FP and vector; constants, nops, direct jumps and a `vsetvli` that keeps the length also finish at rename | part |
| 320 integer + 288 FP registers | 512, shared by both | part |
| 6 ALU, 2 branch | 6 ALU on the big core, 4 on the other two, in pairs that share a queue; 2 of them branch | done |
| Scalar F, D, Zfh, Zfa | 2 FMA pipes (4 cycles; a sum that adds to itself follows itself after 2), 1 divide/square root | done |
| 4 x 256-bit vector lanes, vector crypto | all instructions, 128-bit registers, 2 x 128-bit pipes out of order (on the big core both multiply and both do floating point); uncommon ones one element per cycle | part |

## Memory

| Target | Now | Status |
|---|---|---|
| 3 load + 1 store address | 3 load (2 on the other two cores) + 1 store address (for one store or two neighbours), 2 store data; up to 2 stores written at once | done |
| 64-entry load queue, 48-entry store queue | 128 and 64, already larger; kept | done |
| Store-set prediction, zero-cycle forwarding | PC-indexed store distance with confidence, normal forwarding | part |
| 48 KB L0-D, 192 KB L1.5-D, 64 KB L1-I | 32 KB L1D, 32 KB L1I | part |
| L2 up to 8 MB, ECC, shared by 4 coherent cores | 4 MB shared by 4 coherent cores (`CORES=4`, or cores of two or three sizes together with `TIER=mixed` and `TIER=three`), 512 KB with one core; no ECC | part |
| 32-entry I-TLB, 64-entry D-TLB, 2,048-entry L2 TLB | same sizes; 4 data page walks and 1 instruction walk at once; Sv39/48/57, Svnapot, Svinval | done |
| Stride and stream prefetch | both, each as far ahead as its stream needs, across 4 KiB where the page is larger | done |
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
- Since 2026-12-26 ("Wider after all") the big core has 8 slots a cycle and fills them in few of these programs. Fetch cannot
  always deliver 8: 20% of slots in the sieve, 18% in string scan, 15% in matrix multiply and 13% in sort. CoreMark still waits
  for a checkpoint in 20%, the interpreter for a full ROB in 31%, and sort loses 69% to mispredictions.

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
  (Eight wide has been built since, once what is behind rename could use it: see "Wider after all".)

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
limits the program. Big core, cycles, measured again on 2026-12-26 after the changes under "Wider after all":

| Kernel | Scalar | Vector | Vector x4 | Limited by (best vector version, else scalar) |
|---|---|---|---|---|
| Prefill, int8 | 274,697 | 107,515 | 50,331; 13,413 with dot product | with dot product, almost nothing: work commits in 92% of slots |
| Prefill, fp16 | 55,343 | 16,512 | 7,138 | vector registers: rename stops for one in 55% of slots |
| Prefill, fp32, four tokens at once | 182,916 | - | 32,951 | by count, the two floating-point pipes: 8 pieces of multiply-add an iteration |
| Decode, int8, 768 KiB | 803,463 | 401,595 | 151,869; 48,243 with dot product | memory: the bus is busy 77% of the time; a full vector scheduler (27% of slots) |
| Decode, fp32, 768 KiB | 370,388 | 101,230 | 53,283 | memory: bus 69% busy; load queue (45% of slots) |
| Attention over KV cache | 284,957 | 86,717 | 68,843 | a full vector scheduler (52% of slots); memory bus 49% busy |
| Embedding lookup | 245,527 | 84,274 | 70,234 | a full ROB (56% of slots); 7 reads in flight, 64 possible |
| Embedding lookup, 4K pages | 283,043 | 102,338 | 87,288 | address translation: a page walk is under way 79% of the time, and the ROB is full in 55% of slots |
| Tokenizer | 233,378 | - | - | branch prediction: 80% of slots |
| Graph search | 1,492,570 | - | - | branch prediction (58% of slots), then a full ROB (24%) |

Against the core of 2026-12-23: embedding lookup 144,076 to 98,083, fp32 prefill 51,833 to 33,301, fp16 prefill 14,863 to 7,711,
attention 121,344 to 116,527, int8 decode 258,941 to 250,822; int8 decode with the dot product is slower, 107,456 to 128,974
(see the vector registers under "Ideas from Apple's cores"). Against the table before "Wider, and what was built instead": the scalar
kernels that sum into one register take half the time (fp16 prefill 108,031 to 55,600, fp32 decode 739,187 to 371,062, attention
498,915 to 303,588), scalar int8 prefill and decode are 11% and 13% faster with the fifth ALU, the tokenizer and graph search 3%;
fp16 prefill x4 7,711 to 7,384, attention x4 116,527 to 112,224, fp32 decode x4 1.8% slower, the other vector runs within 0.4%.
Then the vector loads that no longer wait for their old destination (the last item built there): fp16 prefill vector 32,809 to
16,517, fp32 decode vector 210,191 to 109,748 and x4 118,142 to 82,374, int8 decode with the dot product 128,780 to 83,035,
attention vector 149,812 to 103,796; the other 22 runs identical. The three changes of 2026-12-26 (the last items there): the embedding
lookups 6% to 19% faster, scalar attention and x4 2%, graph search 6%, the other 18 runs within 0.1%. Then the changes under "Wider
after all", in geometric means: the 10 scalar runs take 15.1% fewer cycles and the 17 vector runs 23.3%. The largest: int8 prefill
and decode as plain vector code 48% and 46%, int8 decode with the dot product 42% and x4 39%, int8 prefill with the dot product 38%,
attention x4 37%, fp32 decode x4 35%.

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
| Adaptive prefetch | decode waited for lines that had been asked for too late | done: see "Wider after all" |
| Cache bypass, replacement | nothing here is limited by pollution | wait for a program that shows it |
| Adaptive queue and miss limits | a larger window gained under 1% almost everywhere | wait; would save energy more than time |
| Gather and scatter at speed | not measured | add a kernel first |
| Energy per instruction | not measured | the counters below, still to build |
| Core tiers, workload classification, CXL | needs more than one core | big and small cores run together (`TIER=mixed`), and big, mid-size and small ones (`TIER=three`); the classification and CXL are not started |
| SMT | not measured | core tiers preferred |

The agenda expects decode to be limited by memory bandwidth. It nearly is now: fp32 decode keeps the bus 69% busy and int8 decode
with the dot product 77%, where the first items had left fp32 decode at 32%.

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
speed, area and energy are unavailable, so a gain here is a gain in cycles only. The next section takes the question up again, and
some of the answers here did not last.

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
  cores keep four. (Six since the day after.)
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

All of it together (cycles, whole programs, as they were at the end of this section):

| Program | Big, before | Big, after | Change | Mid-size | Small |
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

Measured and not built then. The first two were built a day later, when what is behind them had changed:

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

## Wider after all

The question was asked again on 2026-12-26, this time to build whatever pays. A day earlier eight wide, a sixth ALU and a third load
pipe had brought next to nothing. Those trials measured that day's core correctly, but three things behind rename were holding it
back: prefetchers that asked too late, vector operations that waited or ran without need, and a scheduler queue for each ALU. With
these gone, loops over arrays filled 98% to 100% of the six slots of a cycle, and width was the next limit. The AI kernels (`bench/ai.c`)
are given by their timed part, the benchmarks as whole programs, on the big core unless it says otherwise. Clock speed, area and
energy are still unknown, so a gain here is a gain in cycles only.

Built, each measured on top of the one before:

- **Both prefetchers rebuilt, and 64 misses at once.** Memory answers after 100 cycles and then gives a line every 2, so 50
  requests have to be on their way to keep it busy, and each cache could track 32. The L1 prefetcher learned from every piece of a
  vector load in whatever order the pipes ran them, which is why the repairs tried before made it worse. It now learns once
  for each execution of a load, recognizes one that comes a few steps early or late, and keeps every load as many steps ahead as that
  load needs. The L2 prefetcher starts 12 lines ahead, goes up to 48 as lines follow, and waits for a free miss register, where its
  request used to be lost. A request carries the size of the page it is in, so inside a 64 KiB or 2 MiB page neither
  stops every 4 KiB. int8 decode with the dot product 83,035 to 53,817, fp32 decode x4 82,374 to 58,548, attention x4 109,682
  to 73,498, triad 269,173 to 224,333, random loads 56,296 to 43,221, strided loads 56,671 to 52,383. No part does it alone: the
  64 L2 miss registers by themselves gave int8 decode 8.3%, looking further ahead inside 4 KiB pages made fp32 decode 3.2% and
  attention 7.2% slower (vector), and crossing the pages then gave int8 decode 34.5% and fp32 decode x4 27.9%. The other two cores keep
  their 32 L2 miss registers and look up to 24 lines ahead.
- **A third load pipe on the big core.** fp32 decode x4 58,548 to 52,971, embedding lookup 302,593 to 269,854 (scalar) and 2% to 5%
  (vector), CoreMark 165,459 to 160,283; scalar int8 prefill 2.5% slower, which the ALU pairs below undo. The day before this pipe
  had made fp32 decode 28% slower, because more loads a cycle confused the old prefetcher. Cost: one more lookup port each of the data
  cache, the TLB and the store queue, and more register ports.
- **Both vector pipes multiply on the big core, and an integer multiply-add takes its sum late,** as the floating-point one has since
  the day before: it follows itself after 2 cycles, not 4. int8 prefill with the dot product 21,583 to 16,661 and x4 55,451 to
  50,338. The late sum is in all three cores.
- **Vector moves by renaming.** A compiler puts a `vmv1r.v` in front of every widening sum, and the move took a pipe and 2 cycles in the
  chain. The new name now shares the old one's register, as scalar moves do, but without a list of shared registers: when
  the last committed name of a register is overwritten, nothing in flight can still name it, so it is enough to compare each
  register that a commit overwrites with the 32 committed names. The serial vector unit writes registers in place, so an
  instruction for it waits until every name has a register of its own again. int8 prefill 206,936 to 134,271 (vector), int8 decode
  745,505 to 402,411 (vector) and 250,434 to 159,376 (x4), all with the prefetch distance of the first item.
- **ALUs in pairs.** An operation used to be tied to one ALU when it entered a scheduler. With full queues an ALU was
  idle in 23% of cycles while operations that were ready waited for another one. Two ALUs now share a queue of 48 entries (32 and
  16 on the smaller cores) and take its two oldest ready operations. That comes within 1% of a single queue for all ALUs, whose choice of
  six out of 144 would be the slowest path of the core. At six wide with five ALUs: scalar int8 prefill 17.9%, scalar int8 decode 15.9%, sieve 8.8% faster.
  Multiplies moved from an ALU to the divider's port, which is nearly always free: they wait for loads, filled that ALU's queue and drove
  simple work away from it. Scalar int8 decode 895,268 to 803,506, scalar int8 prefill 1.3%, nothing slower by more than 0.2%. The number of
  ALUs must now be even. Cost: from wake-up to wake-up, which has to fit in one cycle, the queue of a pair is 18 levels of 6-input LUTs
  deep and that of one ALU 14 (Yosys, no wires, queues of 48 and 24 entries with only the fields that the loop needs). It was 27 while
  the second ALU waited for the choice of the first. Now both choose at once: the second oldest operation is the one with exactly one
  older candidate. The choices are the same, and so is every cycle count.
- **Eight wide with six ALUs on the big core, six wide on the mid-size and four wide on the small core.** All three commit as many a
  cycle as they decode, which the smaller two already could. On the big core, together with the pairs: triad 197,163 to 180,870, int8 prefill
  with the dot product 16,661 to 13,416, fp32 prefill of four tokens as scalar code 243,752 to 182,917. The mid-size core committed in
  98% to 100% of its slots in 14 of 43 programs at four wide; six wide takes 9.4% off its geometric mean. The small core gains
  9.9% with four wide, and another 3.5% with 128 vector registers instead of 64, for which code in groups of four waited (int8
  prefill with the dot product 34%, embedding lookup x4 18%). The front end was wide enough on all three: it fetches 32 bytes a cycle or more.
- **Room counted, not assumed.** Rename went on only while every queue behind it had room for a full group of that kind: eight
  loads, eight stores, eight branches. Decode now counts what a group takes, and rename compares that. Embedding lookup 272,262 to
  260,660 (scalar), attention x4 70,124 to 68,810, graph search 1,530,567 to 1,505,805; the small core's scalar kernels 3.0%.
  Assertions check the counts in `CHECK=1` builds, and a fault put in on purpose was caught by them.
- **A `vsetvli zero, zero` that keeps the number of elements** has nothing left to do once decode knows the type, so it finishes
  at rename.
- **A load that runs again goes straight to its lookup.** A load that had waited for a line or for a store's data was sent down
  the pipe from the top, through two stages that it does not need, since it has its address. It now enters the lookup in the next cycle if no
  other load is about to, and it wakes as its line arrives, not a cycle later. Embedding lookup 3% to 6%, tokenizer 1.9%, chained
  loads 1.5%, CoreMark 0.7% faster; the small core's paged loads 7.1%. Cost: a choice between two addresses in front of the lookup.

All of it together, against the core at the end of the last section (cycles, whole programs):

| Program | Big, before | Big, now | Change | Mid-size | Small |
|---|---|---|---|---|---|
| fp32 decode | 208,199 | 179,105 | -14.0% | -12.8% | -23.9% |
| fp16 prefill | 13,411 | 13,157 | -1.9% | -0.2% | -8.0% |
| fp32 prefill in blocks | 47,911 | 47,289 | -1.3% | -0.6% | -12.4% |
| CoreMark | 165,545 | 155,566 | -6.0% | -9.7% | -10.8% |
| Integer chains | 137,307 | 127,951 | -6.8% | -5.8% | -6.0% |
| Interpreter | 90,026 | 85,234 | -5.3% | -12.7% | -8.0% |
| Matrix multiply | 28,586 | 27,552 | -3.6% | -25.3% | -23.7% |
| Chained loads | 2,250,743 | 2,205,047 | -2.0% | -1.7% | -2.4% |
| Paged loads | 146,183 | 143,396 | -1.9% | -4.3% | -8.3% |
| Random loads | 56,296 | 45,812 | -18.6% | -2.2% | -7.6% |
| Strided loads | 56,671 | 51,642 | -8.9% | -1.5% | -1.9% |
| Triad | 269,173 | 180,834 | -32.8% | -36.1% | -32.8% |
| Sieve | 94,678 | 80,557 | -14.9% | -12.6% | -20.1% |
| Sort | 199,676 | 194,536 | -2.6% | -3.3% | -5.9% |
| String scan | 270,454 | 249,613 | -7.7% | -7.4% | -8.8% |
| Tree search | 241,078 | 243,942 | +1.2% | -4.5% | +2.8% |

Over these 16 programs and the 27 runs of the AI table the big core takes 16.1% fewer cycles, the mid-size core 14.8% and the small one
17.6% (geometric means). What got slower: tree search on the big and the small core. A wider core goes further down the wrong
path before a branch is corrected and trains its predictor later (1,982 mispredictions on the big core, 1,827 before), and this
program is one chain of loads and compares that width cannot speed up. Integer chains is new (`bench/kernels.c`): four loops that
each wait for the sum of the round before. It was added because nothing in the set noticed when a trial slowed down such loops by 15%.

Measured and not built:

- **An L2 of 1 MiB for one core,** with the latency of the present 512 KiB: 7.0% fewer cycles in the geometric mean, chained loads
  54.5%, strided loads 48.6%, int8 decode with the dot product 32.0%, scalar embedding lookup 24.2%. But the test arrays are 768 KiB and 1 MiB
  so that they do not fit in 512, and with this they do. It says that a larger cache helps data of just that size, not that the core
  got faster, and every later comparison would lose its memory traffic. It is one number (`L2S`) for whoever wants it. Four cores have 4 MiB.
- **An L1 data cache of 64 KiB** (128 sets): paged loads 15.0% faster, because the page-table entries they need then stay in it,
  embedding lookup with 4K pages 1.4% to 2.1%, tokenizer 1.6%; 0.5% in the mean.
- **A window twice as large** (256 groups, 1,024 registers, 512 vector registers, 256 loads, 128 stores, 128 checkpoints): 4.3% fewer cycles in the
  mean. fp16 prefill x4 33.6% for its vector registers, embedding lookup 8% to 25%, fp32 decode x4 8.8%, CoreMark 3.1%. Nearly
  everything that holds an instruction would double for it.
- **Six ALUs on the mid-size core:** 0.7%; the sieve 7.7%, the interpreter 4.0%. **256 vector registers there:** fp16 prefill x4 28.8% and
  nothing else. **64 checkpoints there:** nothing any more.
- **Other schedulers.** One queue of 144 entries for the ALUs is 0.7% faster than pairs and makes CoreMark 1.4% slower. An idle ALU that takes the second oldest
  operation from one neighbour gives about half of what pairs do. Putting `addi rd, rd, imm` first in a queue that is nearly full helped loops
  over arrays (scalar int8 prefill 9%), but slowed loops that wait for an integer sum by up to 15%; pairs remove the cause. One queue
  for the three load pipes changes only CoreMark (96 entries: 2.8% faster, 48: 2.7% slower), and one shared with store addresses makes the triad 12.4% slower.
- **More of anything else on the big core:** dispatch buffers of 64, an instruction buffer of 128, 128 checkpoints: each within 0.05% in the
  mean. Integer queues of 16 entries for each ALU make graph search 10.2% slower and 20 make it 1.8% slower, so 24 stay.
- **A load queue of 256** was in that list too, but measured again on the finished core it gains 0.3% in the mean, nearly all of it in
  scalar embedding lookup (4.7%, and 6.2% with 4K pages), where a third of the instructions are loads. With memory 300 cycles away
  instead of 100 it gains 0.8%. Virtual load-queue slots cannot gain more than a real queue of twice the size. In a window twice as large
  the queue does matter: with 128 loads instead of 256, the 4.3% above are 1.8%.
- **Ten wide** was not tried. One program of 43 fills more than 94% of eight slots.

## What other people's programs showed

The 21 Embench programs came into the benchmark set on 2026-12-26 because everything before them had been written, or chosen, for this
core. What follows is from 2026-12-27: the big core at latency 100, whole programs, unless it says otherwise.

**A fifth branch in a block.** The branch target buffer held four taken branches for each 32 bytes of code. With five, each pushed another
out, and what the direction predictor had learnt was lost with it, because its tables are banked by the branch's slot: `huffbench` took
82% more cycles at 4 of 16 placements of its code. Now 64 of the blocks have room for a fifth. A new branch takes an empty slot, then one
that belongs to another block (it used to take the same one again and again while others were empty), and one of its own block only one
time in eight. An entry that sends fetch to a place without a branch is dropped; it used to stay and mislead fetch every time. `huffbench`
takes 188,000 to 198,000 cycles at every placement (302,000 to 307,000 at the bad ones before). 35 programs take 0.33% fewer cycles in the
geometric mean: `sglib-combined` 6.4%, `slre` 4.4%, `nsichneu` 1.4%. Random loads take 3.8% more, which is chance in the timing (0.30%
over nine memory latencies). In a Linux boot, up to the same line on the console, mispredictions go from 132,087 to 108,093 and fetches
sent the wrong way from 138,295 to 69,898. It costs about 17 Kbit, 1.6% of the branch target buffer and direction tables (counted from the
sizes, not from a layout).

**Pairs of stores.** Whenever the store queue was full, the cache was already being written in nearly every cycle, one store at a time
(83% of those cycles in a Linux boot, all of them in `statemate`), and only one store address can be computed in a cycle. Now two stores
get through:

- Two committed stores that follow each other are written at once if they fit into 16 bytes of one line. The port is that wide for
  vectors.
- Two neighbouring stores of one size, from one base register to places next to each other, share one address operation: one entry in the
  memory scheduler, one address, one TLB lookup, one search of the load queue. Decode finds them (`stpair_t`). Each keeps its place in the
  reorder buffer, its queue entry and its data operation, so commit, interrupts and forwarding are as before. If anything about the pair
  faults, or it spans two pages that are not both cached memory, the two are done again one by one, and a fault is found at the right
  store.

Stores that leave the queue earlier upset the predictor that decides which loads wait for the address of an older store (`mem_dep_pred`).
Three rules changed in it, without more storage:

- A wait counts as right if the awaited address was the load's. It used to count as needless when the store had left the queue by the time
  the load looked. Merged writes alone had made `slre` 7.7% slower that way.
- A needless wait lowers the count only in one cycle of 16, and a load waits until the count is 0. `nettle-sha256` collides in one block
  of data and not in the next, and 16 needless waits in between had wiped out what was learnt, every time.
- A load that collides with a store now nearer and now further away waits for the nearest of them and all before it, no longer for every
  store.

| Step, each on top of the one before | Cycles, 25 programs |
|---|---|
| Two stores in one write | -0.07% |
| Waits judged by the address | -0.38% |
| Pairs | -1.15% |
| Longer memory, nearest store | -1.90% |

These are geometric means against the core with the new branch target buffer, over the programs that such changes can reach; over 35 it is
1.38%. `slre` takes 15.5% fewer cycles (loads that ran too early: 1,447 to 38), `picojpeg` 6.6%, `sglib-combined` 6.2%, the triad 5.6%,
`wikisort` 4.2%, matrix multiplication (`matmult-int`) 2.5%, CoreMark 2.3%. None of the 35 takes more than 0.1% longer. What it does not
reach is `statemate`: it now loses 54% of its slots to the one store address in a cycle (43% before, and 13% to a full store queue),
because only 2.4% of its stores have a neighbour from the same base register. In nine programs, allowing two sizes or a gap inside 16
bytes would add at most 4.4% of the stores.

Over the 37 programs of `make -C cdawg cycles` the big core takes 1.60% fewer cycles than the day before, the mid-size core 0.99% and the
small one 0.59%; over the 21 of Embench it is 2.42%, 1.70% and 0.92%. The mid-size core takes 1.4% more for the triad, and why is not
known.

**Pairs of loads were not built.** They would save load pipe slots, scheduler entries and load queue entries, and none of these is short.
With four load pipes instead of three, 35 programs take 0.12% fewer cycles, with six 0.26% more, and with a load queue of twice the size
0.27% fewer. A pair would also need a second register to write in each load pipe.

**Two bugs in taking interrupts,** both older than this work, both found by the directed test for the pairs and the one that followed from
it (`tb/stpair.c`, `tb/irqloop.c`). Neither the architecture tests nor the Linux boots had shown them.

- The core took an interrupt only in front of an instruction that was not done yet. In a smooth loop every instruction is done by the time
  it is the oldest: `1: j 1b` never saw its timer interrupt, and a loop over bytes kept one waiting for 32,000 cycles. Now an interrupt is
  taken in front of a finished instruction too, unless that is a system instruction or a load, which may have had its effect; and while
  one waits, instructions commit one by one, so that the core gets past those.
- An interrupt that was taken in the very cycle in which a load from a device started did not stop it: the device saw the load, its result
  was thrown away, and the load ran again afterwards. A claim from the interrupt controller takes the interrupt away, so a lost claim is
  an interrupt that nobody serves. Under timer interrupts 40 to 103 cycles apart, 411 of 2,000 claims were lost; now none is.

**A test for bugs of that kind** (2026-12-27, `run_irq.sh`). Both bugs needed an interrupt in one particular cycle, and no check varied
that. The new one runs programs that know nothing of interrupts: random ones, vector programs whose results must be those of Sail, and
benchmarks, unmodified. The harness raises the four interrupt lines of each core at random moments, half of them a few cycles after
something chosen, such as a cache miss or an access to a device (`tb/irqgen.h`). A small program loaded beside the other one starts it
and serves the interrupts without a trace (`tb/irq_handler.S`). It starts the benchmarks in M-mode, S-mode, U-mode and as the guest of a
hypervisor, all but the first with paging.

The checking model used to accept any address after a trap, so an interrupt that skipped or repeated an instruction could pass. It now
follows the privileged state itself (`tb/trap.h`), in every run of the simulator: which interrupt has to be taken, that one that is due
is taken within 20,000 cycles, where the core goes on after a trap, an MRET or an SRET, what the trap registers read, that an exception
belongs to the instruction it stops, and that a device sees each access once and in order.

| Core | Programs that fail | Interrupts taken |
|---|---|---|
| Big, before the two bugs were fixed | 25 of 56, some for each bug | 6,531 |
| Big, with one of 13 planted faults | 2 to 40 of 40, so each is found | 128 to 7,952 |
| Big, small, mid-size | none of 836 | 220,800 |
| Big, with assertions and clock gating | none of 56 | 18,436 |
| Four cores: small, two sizes, three sizes | none of 24 | 108,272 |

A 14th planted change had no effect: the core guards twice against interrupting a system instruction that is done. With seven of the
faults the interrupts were also tried without aiming, on 80 programs each. Aimed ones made at least as many programs fail with about half
as many interrupts, 14 against 9 where the difference was largest.

The longest wait was 8,394 cycles, for an integer vector divide of 128 bytes, which takes 8,458: it runs one element at a time and is not
interrupted. A gather whose elements all miss the caches could take longer; that was not measured. Not covered: programs that translate data addresses
through MPRV (`mem_pages`, `ctx.c`, `stpair.c`), because an MRET in a handler changes what MPRV means, and interrupts from a performance
counter that overflows, which the model accepts at any time.

## Three sizes from one source

`rtl/common/ooo_pkg.sv` holds all three. The big core is 8 wide, the mid-size core (`TIER=mid`) 6 and the small one (`TIER=small`) 4, from decode to
commit. The two smaller ones have 4 ALUs instead of 6, 2 load pipes instead of 3, and one vector pipe each for floating point and for
multiplies where the big core has two of both. The small core has 32 groups in its ROB instead of 128, 256 physical registers instead
of 512, 128 vector registers instead of 256, and schedulers, queues and predictor tables a quarter to a half the size. The mid-size core
has 64 groups in its ROB, 256 physical registers and 128 vector ones, load and
store queues of 64 entries, 32 branch checkpoints, schedulers of 20 to 32 entries behind dispatch buffers of 8 to 16, two page walks
at once, predictor tables a quarter of the big core's, and two taken branches a cycle as on the big one.

| Cycles, timed part | Big | Mid | Small |
|---|---|---|---|
| CoreMark | 125,647 | 145,874 | 172,272 |
| Sort | 178,419 | 187,985 | 194,756 |
| Tree search | 154,492 | 150,150 | 161,598 |
| Interpreter | 30,185 | 33,793 | 47,854 |
| Sieve | 79,827 | 89,875 | 103,248 |
| Matrix multiply | 23,952 | 25,699 | 35,152 |
| String scan | 157,676 | 228,149 | 257,947 |
| Integer chains | 73,609 | 74,685 | 75,909 |

Area, energy and clock speed have not been measured for any of them. All 16 programs on the three cores:
[docs/baseline.md](docs/baseline.md).

How the mid-size core got its sizes, on 2026-12-25, when it was 4 wide (whole programs, one size changed at a time):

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
  string scan 9.6% faster (346,172 to 312,828) and double that storage. At its present width of 6 the checkpoints gain nothing
  any more; the predictor tables have not been measured again.
- **No help:** 512 physical registers, and schedulers of the big core's size for integer and memory work (CoreMark 0.1%).

At that time the mid-size core was behind the small one in tree search and in fp32 decode, and nobody knew why. At its present width it
is ahead in both, and in tree search it is ahead of the big core as well (see "Wider after all").

## Four coherent cores

`make CORES=4` builds four cores of either size that share a 4 MiB L2 (`TIER=small` for the small ones). The L2 records which L1 data caches hold a line
and which core may write it; it takes a line back before another core writes it. One core uses the same logic with a 512 KiB L2.
A load that ran early on a line that another core has taken since runs again, so loads appear in program order. L2 hits
take 16 cycles inside a 4 MiB L2 and 10 inside a 512 KiB one. Both are guesses: neither has been laid out.

The same work on one core and on four (`run_scale.sh`, memory latency 100, cycles, measured again on 2026-12-26):

| Work | Small, one | Small, four | Speedup | Big, one | Big, four | Speedup |
|---|---|---|---|---|---|---|
| Matrix multiply, shared inputs | 198,335 | 51,157 | 3.88 | 116,457 | 30,363 | 3.84 |
| Triad over 6 MiB | 655,842 | 284,247 | 2.31 | 411,756 | 233,843 | 1.76 |
| Private sums, one atomic each | 101,085 | 27,389 | 3.69 | 83,924 | 21,453 | 3.91 |
| Nothing but atomics on one counter | 20,042 | 45,057 | 0.44 | 20,040 | 43,819 | 0.46 |
| A lock and its data, passed around | 21,106 | 60,313 | 0.35 | 18,103 | 60,309 | 0.30 |

The last two cannot run in parallel; they show what moving a line between cores costs: 11 cycles per atomic, 60 per locked section.
The triad gained 3.2 times from four cores when this table was first made. One big core is 2.4 times as fast on it now, and the memory they share is the same.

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
| Matrix multiply, a quarter for each core | 51,157 | 50,393 | 30,363 |
| Matrix multiply, each free core takes the next row | 51,939 | 38,587 | 29,650 |
| Triad over 6 MiB | 284,247 | 241,763 | 233,843 |
| Private sums, one atomic each | 27,389 | 27,452 | 21,453 |
| Atomics on one counter | 45,057 | 44,519 | 43,819 |
| A lock and its data | 60,313 | 60,221 | 60,309 |

Work cut into equal parts takes as long as on four small cores, because the big ones wait. Work that is handed out as cores become free
takes 38,587 cycles; 37,750 would be the mean speed of the two clusters. The triad, which waits for memory, takes 15% fewer cycles than on four small
cores, and four big ones take only 3% off that. Whether the mix saves area or
energy is not known: neither has been measured.

### Three sizes together

`make TIER=three` builds one big core (hart 0), one mid-size (hart 1) and two small ones (2 and 3) with the same L2. The mid-size
core is a second renamed copy (`core_m`, `ooo_pkg_m`), made by `make_small_copy.py --mid`. `make mp` runs the ordering, atomic and
lock tests on it, with every load and store checked, and the regression does so with new seeds.

| Work, cycles on four cores | Four small | Two and two | One big, one mid, two small |
|---|---|---|---|
| Matrix multiply, a quarter for each core | 51,157 | 50,393 | 50,409 |
| Matrix multiply, each free core takes the next row | 51,939 | 38,587 | 40,203 |
| Triad over 6 MiB | 284,247 | 241,763 | 250,103 |
| Private sums, one atomic each | 27,389 | 27,452 | 27,562 |
| Atomics on one counter | 45,057 | 44,519 | 45,166 |
| A lock and its data | 60,313 | 60,221 | 60,891 |

All columns of these tables were measured on 2026-12-26 with `run_scale.sh`, after the changes under "Wider after all". A mid-size core in
place of the second big one costs 4.2% where rows are handed out as cores become free (40,203 cycles against 38,587), and 3.4% in
the triad; the day before, when it was 4 wide, it cost 7.9% and 2.8%. One big core alone does that work in 111,783 cycles (146,316 the day
before); the mid-size core alone was not measured on it. Linux has not been booted on this build.

## Still to verify

- [x] Boot Linux on the CDAWG core. Linux 6.18.70 with OpenSBI 1.8.1 and a BusyBox shell boots, logs in and runs a command on both
      cores, every instruction checked against the model (first boot, with the earlier L2 and kernel): big 23,793,233 cycles (7.5 minutes to simulate), small 26,533,814 (5.5).
      Built by `linux/build_image.sh`, run by `run_linux.sh linux/image`. No change to the core was needed. Not covered: storage or network devices, long workloads, and Wally's own Buildroot image.
- [x] Programs under Linux, on both cores: `linux/stress.c` (10 self-checking tests: task switches with integer, floating-point and
      vector state, copy on write, protection faults, 2 MiB pages, pipes, code written at run time, signals, threads, files, running
      programs) and CoreMark, whose results are correct (30 iterations: big 106 ms, small 135 ms at 30 MHz; too short for a
      score, and not the bare-metal build). In these runs the model took the privilege mode and trap targets from the core, so only the
      stress test's own checks would have caught a wrong trap. Since 2026-12-27 the model follows both itself.
      Run again on 2026-12-26 after the changes under "Wider after all", with the kernel for several cores: all 10 tests pass on the big and
      the small core (56,910,359 and 63,761,560 cycles with the boot and CoreMark), and CoreMark's results are correct, in 119 ms and 143 ms.
      That is not to be compared with the 106 and 135 ms above, which an earlier kernel gave; the core before these changes has not been
      run on this one. Without Linux, built with the same options, CoreMark takes 10.7% and 12.5% fewer cycles than before them.
      Run again on 2026-12-27, after the fifth branch, the interrupt fixes and the pairs of stores, with the same kernel and programs: all
      10 tests pass on the big and the small core (53,072,005 and 60,946,341 cycles), and CoreMark's results are correct, in 84 ms and 119 ms.
      And once more with the model that follows traps, and with software interrupts for M and external ones for S at random moments
      besides Linux's own (`OPTS="+irq=77 +irqlines=9"`, 78 on the small core): all 10 tests pass on both and CoreMark's results are
      correct, with 157,052 and 161,476 interrupts, none of them waiting longer than 682 cycles (96,347,171 and 107,989,571 cycles,
      since memory and devices take random times too).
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
fix could recover, not a forecast. Those not dated 2026-12-26 were counted before the changes under "Wider after all".

- [x] Fetch lines for stores early (2026-12-25, see "Wider, and what was built instead"). The triad lost 52% of slots to a full
      store queue and then lost 16%. Neighbouring stores are written together since 2026-12-27.
- [x] Study each branch: which ones mispredict, and how long each takes to resolve (2026-12-26). The interpreter's were indirect jumps, and
      are gone. For the rest there is no cheap gain left. Of the mispredictions in sort none is a short forward branch, in string scan
      26% are, in CoreMark and the tokenizer 2%, so turning those into conditional instructions is not worth building. A model of the
      direction predictor, trained 40 branches late as in the core, mispredicts 10% less in string scan with tables four times as
      large or with 12 tables, and no less elsewhere; a corrector on top of it (bias, local history, loop count) saves 8% to 9% in tree
      search and the sieve and nothing in sort or the tokenizer. A misprediction costs about 4 cycles to refill and 6 to 27 on the
      wrong path.
- [x] 256 vector registers instead of 128 on the big core (2026-12-25, see "Ideas from Apple's cores").
- [ ] Sum vectors in any order where the standard allows it (`vfredusum`).
- [ ] Let interrupts into vector instructions that run one element at a time. An integer divide of 128 bytes takes 8,458
      cycles, and an interrupt waits until it is done. The standard lets such an instruction stop between two elements and go on from
      `vstart`.
- [x] `+stats` counted each piece of a vector instruction when it was dispatched, and the instruction once when it committed, so part
      of the committed work of vector code was printed as "wrong path". It now counts pieces at both ends (2026-12-26).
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
- [x] Rebuild the L1 stride prefetcher's training on purpose, then add a third load pipe (2026-12-26, see "Wider after all").
- [ ] Ask early for the lines that a loaded index points to (`a[b[i]]`). In the embedding lookups each lookup misses, 7 reads are under
      way where 64 could be, and the ROB is full in 55% to 64% of slots (2026-12-26). It is the data-dependent prefetcher of the
      table at the top and needs its constant-time switch.
- [x] Let the two ALUs of a pair choose at the same time (2026-12-26, see "Wider after all").
- [x] Do two neighbouring stores as one access (2026-12-27, see "What other people's programs showed", which also says why loads are not).
      Of the pairs that could be fused, only loads and stores promised much (2026-12-26). Fusing every pair would save 7.0% of the retired
      instructions in the 43 programs, 4.8% in CoreMark and 9.8% in 21 programs of Embench. What the pairs cost was measured without
      building anything: a copy of the instruction that fusing would save was put before each pair. In 20 Embench programs, against the
      mean of four code placements, the copies cost 3.0% for loads and stores (standard error 1.3; 8.2% in the seven programs where fusing
      them would save 2% of the instructions or more), 0.6% (0.8) for pairs that write one register, and nothing for an ALU operation with
      its branch (-0.9%, 0.7). A nop for each pair, which takes only a place in rename and in the ROB, costs 0.9% (0.8), so sharing a ROB
      entry is not where the gain is.
- [x] Five taken branches in one 32-byte block (2026-12-27, see "What other people's programs showed").
- [ ] Compute two store addresses in a cycle. `statemate` loses 54% of its slots to the one there is (60,780 stores in 62,504 cycles), and
      pairs do not help it, because its stores go to scattered places. It needs a second search of the load queue. What it would gain
      has not been measured (2026-12-27).
- [ ] `vsetvli rd, rs1` takes two ALU operations, and the vector code behind it waits for the length. Predicting that the length is the
      longest one would free both (2026-12-26: fp32 decode as plain vector code loses 35% of slots to a full integer scheduler).
- [ ] Find out why a store queue of 32 entries is slower on the triad than one of 16 or 64 (mid-size core at 4 wide: 562,836 cycles
      against 431,611 and 415,776).

Needed to judge these:

- [ ] Estimate clock speed and area with open-source tools ([EDA.md](EDA.md)). Only work per cycle has been measured, and a gain there is a
      loss if it slows the clock by more.
- [x] Add programs that were not written for this core (2026-12-26): 21 of Embench are in `make -C cdawg cycles`. Tuning to the small
      benchmarks may not carry over, and the first runs showed it (see "What other people's programs showed").

Not planned, on the evidence above: more than 8 wide, larger L1 caches, a larger window, a micro-op cache, value prediction, bigger
schedulers and simple memory renaming. (8 wide and a sixth ALU stood here for a day: what a trial says holds for the core it was run on.)

## Order of work

1. Done: boot Linux. (Address translation, PMP, a PLIC model and the privileged tests are done.)
2. The rest of "Still to build: performance". (Move elimination, load-address fusion, pairs of stores,
   two taken branches per cycle, the AI table's first items, everything under "Wider, and what was built
   instead" and "Wider after all", and the branch study are done; a micro-op cache waits for a program that needs it.)
3. Vector: strided and indexed memory at speed, divide and square root. (The rest runs in two 128-bit out-of-order pipes.)
4. (Done: the hypervisor, pointer masking, state enables and counter overflow.)
5. (Done: an L2 shared by 4 coherent cores, of two or three sizes together.) Next: a cache between L1D and L2, ECC, and Linux on four big cores.
6. Stack-pointer tracking, data-dependent prefetcher with a constant-time switch.
7. Matrix, once VME has stable text. Zicfilp and Zicfiss can go in at any point.
