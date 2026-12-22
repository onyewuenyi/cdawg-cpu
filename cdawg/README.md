# CDAWG out-of-order core

A superscalar, out-of-order RV64 core that lives beside CORE-V-Wally's 5-stage pipeline. Wally itself is
unchanged except for an optional TAGE predictor (`BPRED_TYPE = BP_TAGE`, configurations `tage_rv64gc` and `tage_rv32gc`).

**ISA today:** RV64IMAC, Zba, Zbb, Zbc, Zbs, Zcb, Zicond, Zicsr, Zicntr, Zihpm (counters read zero), Zifencei, Sstc,
M/S/U modes. Misaligned loads and stores are handled in hardware.

## Pipeline

`F2 predict+fetch | F3 align | decode | rename/dispatch | select | operand read | execute | ... | commit`

| | |
|---|---|
| Fetch | 32 bytes/cycle, 32 KiB 8-way I-cache, 64-entry fetch target queue, no bubble on predicted-taken branches |
| Prediction | 4 branches per block: 4K-entry BTB, 6-table TAGE on a 200-bit path history, 32-entry return stack |
| Rename | 6 wide, 256 physical registers, 64 branch checkpoints (one-cycle recovery) |
| Window | 256-entry reorder buffer, 128 loads, 64 stores, 8-wide commit |
| Schedulers | 64 integer, 48 memory, 32 store-data, oldest-ready-first |
| Execute | 4 ALU (2 branch, 1 multiply) + divide, 2 loads, 1 store address, 2 store data per cycle |
| Memory | speculative loads with violation detection and a wait predictor, store forwarding |
| L1D | 32 KiB 8-way, 16 outstanding misses, PC-indexed stride prefetcher |
| L2 | 512 KiB 8-way, 32 outstanding misses, 8-stream prefetcher |

## Use

    source ../cdawg-env.sh
    make                         # build the simulator (Verilator)
    ./run_tests.sh [suite ...]   # riscv-arch-test, unprivileged suites
    ./run_random.sh SEED COUNT LATENCY
    bench/run_mem.sh             # memory kernels, prefetchers on and off
    build/Vcdawg_top [+stats] [+trace=N] [+lat=N] [+nopf] [+nocheck] prog.elf

To rebuild the architecture tests after changing the ISA, edit `MISSING` in `make_act_config.py`, run it, then in
`../addins/riscv-arch-test` run `mise exec -- make CONFIG_FILES=$WALLY/cdawg/act/test_config.yaml`.

Every committed instruction is compared with an independent C++ model (`tb/iss.h`). CSR reads and device loads are
taken from the RTL, so those are covered only by the architecture tests.

## Known limits

- **Never synthesized.** Everything measured is per clock. Several paths are written for clarity, not frequency: next-fetch
  selection, the age-matrix schedulers, the load/store queue searches, and single-cycle store-drain tag lookup.
- No F/D, address translation or PMP enforcement, so it cannot boot Linux.
- No PLIC in the harness, so external interrupts are untested.
- Not yet connected to Wally's uncore; the harness models memory and devices.

## Not started

Instruction fusion, uop cache, memory renaming, value prediction, V, H, matrix, multicore coherence, SMT.
