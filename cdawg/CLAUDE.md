# CDAWG: guide for Claude Code

An out-of-order RV64 core beside CORE-V-Wally. Start Claude Code at the repository root: the shared settings, hook and permissions load
only from there. [README.md](README.md) describes the design, [SPEC.md](SPEC.md) the status, measurements and order of work,
[SESSIONS.md](SESSIONS.md) how to set up a new machine.

## Commands (from the repository root)

| Command | What it does | Time |
|---|---|---|
| `make -C cdawg` | build the big core (`small`, `mid`: the other two sizes) | about 1 minute, less when little changed |
| `make -C cdawg lint` | Verilator lint of the three cores, alone, in fours and in builds of two and three sizes; prints FILE:LINE of new messages only | 3 minutes, nearly all of it for four big cores |
| `make -C cdawg smoke` | architecture-test sample, random programs, a few with random interrupts, and the directed tests (`run_directed.sh`), big core | 1.5 minutes, plus the build |
| `make -C cdawg irq` | interrupts at random moments for programs that know nothing of them (`run_irq.sh`): three cores, then four small ones | about 2 minutes, plus the builds |
| `make -C cdawg mp` | four small cores, then two big and two small, then one big, one mid-size and two small: ordering, atomics, locks, shared lines, with every load and store checked | 1 minute each, plus the builds |
| `make -C cdawg cycles` | 37 benchmarks (CoreMark, 15 of our own, 21 of Embench) on the three cores, compared with the baseline | 1.5 minutes |
| `make -C cdawg gating` | clock gating on against off: traces, assertions, share of cycles that need a clock | 3 minutes, plus 6 builds |
| `make -C cdawg regress` | everything, the three cores, four small ones, and the builds of two and three sizes | 30 to 40 minutes (33, 38 and 34 in the last three runs, 52 beside other work), less when repeated with an unchanged simulator. Run it in the background |

Linux: `cdawg/linux/build_image.sh` (Docker, 2 minutes, once), then `cdawg/run_linux.sh linux/image` (5 to 8 minutes; `CMD=workload` in front: a stress test and CoreMark too; `test`: the boot path only, seconds; `OPTS="+irq=SEED +irqlines=9"`: random interrupts too). One architecture suite: `cdawg/run_tests.sh Zfh`. One program: `cdawg/build/Vcdawg_top [+stats] [+trace=N] prog.elf`.
An architecture test that this same simulator has already passed is skipped and counted as "skipped: passed earlier"; any change to the
simulator or the test runs it again, and so does another number of build jobs (`BJ=`), which changes the simulator's file but not what
it does. `RERUN=1` in front of any of these commands runs everything.
Four cores: `CORES=4`, with `THREADS=4` for long runs (`build-small-quad-t4`); `TIER=mixed`: two big ones (harts 0 and 1) and two small (`build-mixed-quad`); `TIER=three`: one big, one mid-size, two small (`build-three-quad`). One mid-size core: `TIER=mid` (`build-mid`). `+harts=N` starts only the first N; `cdawg/run_scale.sh` compares one with four.
Variants: `GATING=1` (clock gating on; default off), `ASIC=1` (latch-based gates), `CHECK=1` (assertions, random data in idle gated registers).
Each has its own folder, such as `build-gated-check`. There is no synthesis or power command: no such tool is installed ([EDA.md](EDA.md)).

## Where things are

| Folder | Contents |
|---|---|
| `rtl/common` | `ooo_pkg`: every size of the three cores (`CDAWG_MID` and, inside it, `CDAWG_SMALL`: each appears once, and `make_small_copy.py` turns one over for a build of several sizes), shared types, gating switches; `gated_regs`, `clock_gate`, `operand_isolate` |
| `rtl/fe` | front end: fetch, I-cache, branch prediction, instruction buffer, scalar and vector decode |
| `rtl/ooo` | out-of-order control: `rename`, `rob`, `dispatch_buf`, `iq`, `int_regfile`, `csr`; `core` connects everything and holds the pipes, serial unit and commit |
| `rtl/ex/int`, `rtl/ex/fp`, `rtl/ex/vec` | integer, floating-point and vector units |
| `rtl/mem`, `rtl/l2` | `lsu` (pipes and queues), L1 data cache, prefetch and dependence prediction, TLB and page walker; L2 |
| `tb`, `bench`, `act`, `linux` | simulator harness and checking model; benchmarks; generated architecture-test configuration; device tree, boot test, image build and kernel options |
| `docs` | [block map](docs/fub_map.md), [baseline](docs/baseline.md), [clock-gating report](docs/pilot_report.md) and the files the checks compare with |

## Rules

- **Testing:** make the whole change, however large, then test once. Lint while editing; smoke and cycles when it builds; regress once,
  with a new `SEED=`, before RTL changes are pushed. Changes to documents need no tests.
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
- Sizes and shared types go in `ooo_pkg`. A new size needs a value for each of the three cores.
- `rtl` is grouped by cluster (folder) and block (one module per file, same name). The Makefile finds new files by itself; only a new
  package has to be added there.
- Names are short but say what the block does: `fp_arith_pipe`, not `fpipe`.
- Make a block its own module when its boundary is small. Keep tightly connected logic together, such as the load and store queues.
- Comments explain why, briefly. No em dashes in anything written.

## Traps

- The simulator is built with `--noassert` and has no X values: assertions in the RTL run only in `CHECK=1` builds.
- zsh does not split variables into words: `make $V` with `V="A=1 B=1"` sets A to `1 B=1`.
- With four cores, the model judges a store when the cache is written, not when it commits, and a load against the last 64 cycles (`tb/smp.h`).
- In a build of several sizes the small cores are `core_s` and so on, generated in `build-mixed-quad/copy` (mid-size: `core_m`, in `copy-mid`): edit the originals. A module has to be
  instantiated as `name [#(...)] instance (...)` on one line to be found.
- A simulation with `THREADS=4` runs many times slower when other programs use the remaining processors. Run it alone.
- Table and queue sizes must be powers of two unless the block says otherwise: a 48-entry TLB lost entries without an error (`tlb` now refuses it).
- A line that many cores want must reach each of them in turn: anything that picks a request in the L2 has to be fair.
- The checking model does not cover vector results, access rights or CSR reads other than those of the trap registers. The architecture
  tests and `run_vrandom.sh` do. It does follow traps (`tb/trap.h`): a change to a trap CSR in `csr.sv` has to be made there too.
- `run_irq.sh` cannot interrupt a program that uses MPRV (`mem_pages`, `ctx.c`, `stpair.c`): an MRET in the handler changes its meaning.
  A program with a trap handler of its own has to pass interrupts on, as `tb/vflow.py` does.
- Sail is the reference for vector sums, so floating-point reductions add in element order.
- `vdot4*` is a draft and off until bit 0 of CSR 0x7c0 is set. Only `run_vdot.sh` tests it.
- `vsetvl` with the type in a register runs alone, so a test that needs vector instructions to overlap must use `vsetvli`:
  the first `tb/vkeep.c` passed three planted faults because of it. Plant a fault to see that a new test reaches its target.
- `NALU` must be even: two ALUs share a queue. The harness takes the commit width to be the same as the decode width.
- Rename goes on when the group fits, by the counts that `decode_stage` makes (`need_t`). An instruction that takes a new kind of
  entry has to be counted there, or a queue overflows. Assertions in `CHECK=1` builds compare the counts with what is taken.
- An interrupt can be taken in front of an instruction that is done. One that changes something outside the core, or the core's only copy of
  something, before it commits has to be in `hfx` (`core`), and must not start in the cycle of `irq_take`. `run_irq.sh` and
  `tb/irqloop.c` test it.
- The second of a pair of stores (`stpair_t`) has no address operation of its own: whatever a store gets from it, such as an address or
  "done", has to be given to both.
- Two names can share a vector register after a move. Anything that writes vector registers in place has to wait for `vn_ok`.
- A trial tells about the core it ran on: a third load pipe made fp32 decode 28% slower, and 10% faster once the prefetcher was right.
