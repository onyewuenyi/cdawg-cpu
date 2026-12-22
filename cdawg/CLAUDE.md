# CDAWG: guide for Claude Code

An out-of-order RV64 core beside CORE-V-Wally. Start Claude Code at the repository root: the shared settings, hook and permissions load
only from there. [README.md](README.md) describes the design, [SPEC.md](SPEC.md) the status, measurements and order of work,
[SESSIONS.md](SESSIONS.md) how to set up a new machine.

## Commands (from the repository root)

| Command | What it does | Time |
|---|---|---|
| `make -C cdawg` | build the big core (`small`: the small one) | about 1 minute, less when little changed |
| `make -C cdawg lint` | Verilator lint of both cores; prints FILE:LINE of new messages only | 10 s |
| `make -C cdawg smoke` | architecture-test sample and random programs, big core | 15 s, plus the build |
| `make -C cdawg cycles` | 15 benchmarks on both cores, compared with the baseline | 1 minute |
| `make -C cdawg regress` | everything, both cores | about 15 minutes; run it in the background |

One architecture suite: `cdawg/run_tests.sh Zfh`. One program: `cdawg/build/Vcdawg_top [+stats] [+trace=N] prog.elf`.
There is no synthesis or power command: no such tool is installed ([EDA.md](EDA.md)).

## Where things are

| Folder | Contents |
|---|---|
| `rtl/common` | `ooo_pkg`: every size, both cores (`CDAWG_SMALL`), shared types |
| `rtl/frontend`, `rtl/decode` | fetch and prediction; scalar and vector decode, `vfields.svh` (vector fields and legality) |
| `rtl/core` | rename, reorder buffer, commit, register files (`core`), schedulers (`iq`), `csr` |
| `rtl/execute`, `rtl/vector` | integer and scalar FP units; vector pipes and the serial vector engine |
| `rtl/memory` | load/store unit and L1D, TLB and page walker, L2 |
| `tb`, `bench`, `act` | simulator harness and checking model; benchmarks; generated architecture-test configuration |
| `docs` | [block map](docs/fub_map.md), [baseline](docs/baseline.md) and the files the checks compare with |

## Rules

- **Before a commit:** lint and smoke. **Before a push:** regress, with a new `SEED=`.
- **A failing check is a finding.** Never delete, skip or loosen a test, an assertion or a known-warnings list to get a pass.
- **Cycle counts:** a change that should not affect timing must leave `cycles` identical. One that should: measure `+stats` before and
  after, then record new numbers with `UPDATE=1 cdawg/run_cycles.sh` and explain them in SPEC.md.
- **Report only what was measured.** Label estimates.
- **Do not edit** `addins/`, `config/deriv/`, `cdawg/act/` (change `make_act_config.py`) or the build folders.
- **Wally's own files** (`src/`, `testbench/`, ...) belong to upstream: change them only when there is no other way.
- The lint hook runs after the Edit and Write tools only. After changing RTL from a shell command, run lint yourself.

## Conventions

- Two spaces, lines up to about 140 characters, SPDX header, a first line saying what the file is for.
- `always_ff` and `always_comb`; give every `always_comb` output a default. Packed structs for what moves down a pipeline.
- Sizes and shared types go in `ooo_pkg`. A new size needs a value for both cores.
- A new RTL file has to be added to `RTL` in the Makefile, in compile order.
- Comments explain why, briefly. No em dashes in anything written.

## Traps

- The simulator is built with `--noassert` and has no X values: assertions in the RTL do not run in the normal build.
- The checking model does not cover vector results, traps or CSR reads. The architecture tests and `run_vrandom.sh` do.
- Sail is the reference for vector sums, so floating-point reductions add in element order.
- `vdot4*` is a draft and off until bit 0 of CSR 0x7c0 is set. Only `run_vdot.sh` tests it.
