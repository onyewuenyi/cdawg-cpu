# Functional unit blocks

One folder per cluster, one file per block; the module has the file's name. Paths are under `cdawg/rtl`; `src/` is Wally's.

| Cluster | Block | What it does |
|---|---|---|
| `fe` | `frontend` | next fetch address, return stack, fetch target queue, predictor training |
| | `icache` | instruction cache, 32 KiB |
| | `btb`, `tage_mp`, `ittage`, `two_taken_pred` | branch targets; direction; indirect targets; second taken branch per cycle |
| | `fetch_align`, `ibuf` | finds instructions in fetched blocks; instruction buffer |
| | `decode_stage` | decodes a group, splits vector instructions into 128-bit operations |
| | `decoder`, `vdec`, `rvcexp`, `fp_illegal` | scalar decode; vector decode; compressed instructions; legality of FP instructions. Use Wally's `decompress` and `fctrl` |
| `ooo` | `core` | connects the clusters; pipeline registers, wake-up, vector bypass, serial unit, commit |
| | `rename` | rename maps, free lists, branch checkpoints, move elimination |
| | `rob` | reorder buffer |
| | `iq`, `iq_split` | schedulers: one shared by several ports, or one per port |
| | `int_regfile` | integer and floating-point registers, with bypass |
| | `csr` | CSRs, traps, privilege |
| `ex/int` | `alu`, `mulpipe`, `divider` | |
| `ex/fp` | `fp_arith_pipe` | add, multiply, fused multiply-add, compare, convert; 4 cycles. Wraps `src/fpu` |
| | `fp_divsqrt_pipe` | divide and square root, iterative |
| `ex/vec` | `vpipe` | one 128-bit vector pipe |
| | `valu`, `vmuls`, `vdot4`, `vperm`, `vmerge`, `vcrypto` | its parts: integer, multiply, dot product, permute and reduce, masking, crypto (Wally's `src/ieu/aes`) |
| | `vfred` | floating-point sums |
| | `vec`, `vfest` | serial engine for uncommon vector instructions; also holds the vector registers and vector CSRs |
| `mem` | `lsu` | load and store pipes, load and store queues, miss registers, atomics, uncached accesses |
| | `dcache` | L1 data cache, 32 KiB, with write-back buffer |
| | `mem_dep_pred`, `stride_prefetch` | loads that must wait for a store; prefetcher |
| | `tlb`, `ptw` | first-level TLB; page walker with the second-level TLB |
| `l2` | `l2` | L2 cache and stream prefetcher |
| `common` | `ooo_pkg`, `vpipe_pkg` | sizes and shared types |

`cdawg_top.sv` joins the core and the L2; the harness in `tb` models memory and devices. `fe/vfields.svh` is included by `vdec`, `vpipe`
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

It has no valid input, so its data registers are clocked every cycle. No clock gating exists in `cdawg/rtl` today.
Wally's `src/generic/clockgate.sv` is available.
