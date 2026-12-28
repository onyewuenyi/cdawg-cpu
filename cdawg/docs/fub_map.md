# Functional unit blocks

One folder per cluster, one file per block; the module has the file's name. Paths are under `cdawg/rtl`; `src/` is Wally's.

| Cluster | Block | What it does |
|---|---|---|
| `fe` | `frontend` | next fetch address, return stack, fetch target queue, predictor training |
| | `icache` | instruction cache, 32 KiB |
| | `btb`, `tage_mp`, `ittage`, `two_taken_pred` | branch targets; direction; indirect targets; second taken branch per cycle |
| | `fetch_align`, `ibuf` | finds instructions in fetched blocks; instruction buffer |
| | `decode_stage` | decodes a group, splits vector instructions into 128-bit operations, finds pairs of stores, counts what each group needs |
| | `decoder`, `vdec`, `rvcexp`, `fp_illegal` | scalar decode; vector decode; compressed instructions; legality of FP instructions. Use Wally's `decompress` and `fctrl` |
| `ooo` | `core` | connects the clusters; pipeline registers, wake-up, vector bypass, serial unit, commit |
| | `rename` | rename maps, free lists, branch checkpoints (returned when their branches have executed); moves (vector registers too), constants and instructions without a result finish here |
| | `rob` | reorder buffer: instructions in groups, the registers they write in a log; puts the oldest together again for commit |
| | `iq`, `iq_split` | schedulers: one queue shared by several ports; a queue for each pair of ALUs, for multiply and divide, and for each memory port |
| | `dispatch_buf` | where renamed instructions wait, in order, for room in their scheduler |
| | `int_regfile` | integer and floating-point registers, with bypass |
| | `csr` | CSRs, traps, privilege |
| `ex/int` | `alu`, `mulpipe`, `divider` | |
| `ex/fp` | `fp_arith_pipe` | add, multiply, fused multiply-add, compare, convert; 4 cycles, and the addend may arrive a cycle after the factors. Wraps `src/fpu` |
| | `fp_divsqrt_pipe` | divide and square root, iterative |
| `ex/vec` | `vpipe` | one 128-bit vector pipe |
| | `valu`, `vmuls`, `vdot4`, `vperm`, `vmerge`, `vcrypto` | its parts: integer, multiply, dot product, permute and reduce, masking, crypto (Wally's `src/ieu/aes`) |
| | `vfred` | floating-point sums |
| | `vec`, `vfest` | serial engine for uncommon vector instructions; also holds the vector registers and vector CSRs |
| `mem` | `lsu` | load and store pipes, load and store queues, miss registers, atomics, uncached accesses; early lines for stores; vector loads that wait for their old destination; pairs of stores, and two stores in one write |
| | `dcache` | L1 data cache, 32 KiB, with write permission per line and an ordered queue for write-backs and answers to L2 |
| | `mem_dep_pred`, `stride_prefetch` | loads that must wait for a store; prefetcher that learns how far each load moves |
| | `tlb`, `ptw` | first-level TLB; page walker with the second-level TLB |
| `l2` | `l2` | L2 cache, stream prefetchers, and the directory that keeps the L1 data caches of several cores coherent |
| `common` | `ooo_pkg`, `vpipe_pkg` | sizes, shared types, gating switches |
| | `gated_regs`, `clock_gate`, `operand_isolate` | registers clocked only when needed; the clock gate for ASIC builds; idle logic inputs held at zero |

`cdawg_top.sv` joins one core or four and the L2 (in a build of several sizes the smaller cores are `core_s` and `core_m`, renamed copies with the small and the mid-size core's sizes); the harness in `tb` models memory and devices. `fe/vfields.svh` is included by `vdec`, `vpipe`
and `vec`.

## Kept together on purpose

- **Load and store queues** (`lsu`): every load searches the store queue and every store the load queue, in the same cycle.
- **Commit and the serial unit** (`core`): both work on the instruction at the head and stop each other.
- **Vector registers** (`vec`): the serial engine reads and writes them directly. The first candidate if this is taken further.

## Copies of `fp_arith_pipe`

| Where | Big core | Small core |
|---|---|---|
| Scalar pipes (`core`) | 2 | 2 |
| Vector pipes (`vpipe`, 8 per pipe with floating point) | 16 | 8 |
| Vector sums (`vfred`) | 1 | 1 |
| Serial vector engine (`vec`) | 1 | 1 |
| Total | 20 | 12 |

It was the first block with clock gating, switched on with `GATING=1`. Its enable follows the operation down the pipe; vector lanes
without an element stay off. The data registers of the vector pipes (`vpipe`, with its `vcrypto`) are gated the same way, each pipe
by its own valid bits. `clock_gate` wraps Wally's `src/generic/clockgate.sv`. Results and what to gate next:
[pilot_report.md](pilot_report.md).
