# Functional unit blocks

Which files and modules make up each block. Paths are under `cdawg/rtl` unless they start with `src/`, which is Wally's.

| Block | Files | Modules | Notes |
|---|---|---|---|
| Fetch | `frontend/frontend.sv` | `frontend` | I-cache, BTB, return stack, fetch target queue, alignment, instruction buffer |
| Branch prediction | `frontend/tage_mp.sv`, `frontend/ittage.sv` | `tage_mp`, `ittage` | direction; indirect targets |
| Scalar decode | `decode/decoder.sv` | `decoder`, `rvcexp` (in `core.sv`), `fpillegal` (in `fpunit.sv`) | uses Wally's `decompress` and `fctrl` |
| Vector decode | `decode/vdec.sv`, `decode/vfields.svh` | `vdec` | `vfields.svh` is included by `vdec`, `vpipe` and `vec` |
| Rename, reorder buffer, commit, register files, bypass | `core/core.sv` | `core` | also the serial unit at the head of the reorder buffer |
| Schedulers | `core/iq.sv` | `iq`, `iq_split` | one instance per port or shared |
| CSRs, traps, privilege | `core/csr.sv` | `csr` | |
| Integer execute | `execute/exec_units.sv` | `alu`, `mulpipe`, `divider` | |
| Scalar floating point | `execute/fpunit.sv` | `fpipe`, `fdivpipe` | wraps `src/fpu`; `fpipe` is also used by the vector blocks |
| Vector pipes | `vector/vpipe.sv` | `vpipe`, `vmerge`, `valu`, `vmuls`, `vdot4`, `vperm`, `vfred` | `vfred`: floating-point sums |
| Serial vector engine | `vector/vec.sv`, `vector/vfest.sv` | `vec`, `vfest` | uncommon instructions; also holds the vector CSRs and registers |
| Vector crypto | `vector/vcrypto.sv` | `vcrypto` | uses Wally's AES units (`src/ieu/aes`) |
| Load/store and L1D | `memory/lsu.sv` | `lsu` | queues, forwarding, misses, stride prefetcher |
| Translation | `memory/mmu.sv` | `tlb`, `ptw` | second-level TLB is in `ptw` |
| L2 | `memory/l2.sv` | `l2` | stream prefetcher |
| Shared types and sizes | `common/ooo_pkg.sv` | `ooo_pkg` | |
| Top | `cdawg_top.sv` | `cdawg_top` | core and L2; the harness models memory and devices |

## Copies of `fpipe`

| Where | Big core | Small core |
|---|---|---|
| Scalar pipes (`core`) | 2 | 2 |
| Vector pipes (`vpipe`, 8 per pipe with floating point) | 16 | 8 |
| Vector sums (`vfred`) | 1 | 1 |
| Serial vector engine (`vec`) | 1 | 1 |
| Total | 20 | 12 |

`fpipe` has no valid input, so its data registers are clocked every cycle. No clock gating exists in `cdawg/rtl` today.
Wally's `src/generic/clockgate.sv` is available.
