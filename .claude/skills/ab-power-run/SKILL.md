---
name: ab-power-run
description: Compare gated and ungated builds of the CDAWG core from the same commit on the same program, and report the power proxy, cycles and trace equality. Use to measure a clock-gating or isolation change.
argument-hint: "[program.elf ...]"
---

# Compare gated and ungated builds

**Quickest:** `make -C cdawg gating` builds the variants and does steps 2 to 5. Read its output, then report. The switches are
`GATING_EN` and one `GATE_*` per block in `cdawg/rtl/common/ooo_pkg.sv`.

1. Commit or stash first, so both builds come from one commit. Record its hash.
2. Build both variants: `make -C cdawg` and `make -C cdawg GATING=1`, and the same with `TIER=small`. Folders are chosen automatically.
3. Run the same programs to completion on both. Default: the ones in `cdawg/run_cycles.sh`.
4. **Equivalence:** retired trace (`+trace=N`, on stderr) and total cycles must be identical. Any difference is a defect: stop and report it.
5. **Proxy:** for each gated register group, flop count times the fraction of cycles its clock is enabled, before and after.

## Rules for the numbers
- No power tool is installed here. Label the result "proxy: flop count x clock-enable fraction". Never convert it to watts.
- Label every figure measured, proxy or unavailable. Area and timing are unavailable unless a synthesis run produced them.
- Clock-tree, memory and leakage power are not in the proxy. Say so.

## Report
Commit, commands, programs, instructions, cycles (on and off), IPC, FP operations per cycle, trace equality, then the proxy by
register group and block, the clock gates added, and what the result does not show.
