# Clock-gating pilot: `fp_arith_pipe`

Measured 2026-12-22 on commit `86714847c`. Every figure is marked **measured** (counted in simulation or in the source), **proxy** (stands
in for power) or **unavailable**. Repeat the comparison with `make -C cdawg gating`.

## Result

Gating works, changes nothing a program can see, and stays off by default (`GATING=1` turns it on). On the big core the gated registers
need a clock in 2.4% of cycles on average over the 15 benchmarks and in 17.5% at most; ungated it is always 100% (proxy). They are 18% of
the core's registers outside arrays. Whether this saves power is likely but unproven: no power, area or timing tool is available.

## What was built

- `gated_regs`: a group of registers with an enable. A clock enable in simulation and on an FPGA, one latch-based clock gate with `ASIC=1`.
- `operand_isolate`: holds the inputs of idle logic at zero.
- `fp_arith_pipe` has a valid input that travels with the operation and enables each stage. There are 20 copies in the big core and 12 in
  the small one, each with 3 gates over 734 registers. Vector lanes without an element stay off.
- `GATING_EN` in `ooo_pkg`, and one switch per block (`GATE_FP_ARITH`).

## Share of cycles in which the gated registers need a clock (proxy)

| Program | Big core, 14,680 registers | Small core, 8,808 registers |
|---|---|---|
| ai_fp32_blocked | 17.5% | 19.0% |
| ai_fp16 | 10.0% | 14.0% |
| ai_decode | 5.6% | 9.1% |
| matrix | 3.1% | 3.0% |
| the other 11 | 0% | 0% |
| mean of 15 | 2.4% | 3.0% |

The proxy is registers times the share of cycles with the enable set. It leaves out the clock tree, the logic between the registers,
memories, leakage, the gates themselves, and the control registers inside Wally's `fctrl`, which are still clocked every cycle.

## Evidence that behavior is the same (measured)

| Check | Result |
|---|---|
| Retired instructions and their cycles, 15 benchmarks: gating on, on with latches, on with random data in idle registers | 90 of 90 runs identical to ungated |
| Architecture tests with gating on | 4,591 of 4,591 (big), 650 of 650 selected (small) |
| Random programs with gating on | 90 of 90 scalar, 120 of 120 vector |
| Floating-point and vector tests with assertions and random idle data | 907 of 907 |
| Two enable bugs planted on purpose | both caught by the architecture tests; the assertion caught the lane bug |

The trace holds no vector results or exception flags, so for those the architecture tests and the comparison with Sail are the evidence.

## Cost

| | |
|---|---|
| Added per copy (measured in the source) | 4 valid bits, 3 clock gates, 192 AND gates on the operands |
| Cycles | none (measured) |
| Area, clock speed, power | unavailable. The AND gates sit in front of the first multiply-add stage and could lengthen that path |

The review removed a fourth gate: it covered only 7 registers, and in the serial vector engine its enable came from slow decode logic.

## What to gate next

The big core has 82,346 registers outside arrays of 16 or more entries (measured from the source; synthesis will remove unused ones). The
groups below are clocked every cycle today although a valid bit already says when they hold something. Mean and highest share are over
the same 15 benchmarks, measured with counters in a scratch copy of the RTL. "Idle" is registers times the share of cycles without need.

| Order | Group | Registers | Clock needed: mean, highest | Idle (proxy) | Why this place |
|---|---|---|---|---|---|
| 1 | L2 response pipe, 9 of its 10 stages (`l2`) | 4,680 | 2.8%, 13% | 4,549 | Simplest: wide data, and each stage's enable is the valid bit in the stage before it |
| 2 | Vector pipe data, V1 to V4, with crypto (`vpipe`, `vcrypto`) | 5,376 | 7.8%, 46% | 4,957 | Same pattern and enables as the pilot. Crypto logic runs on every operand today: isolate it too |
| 3 | Instruction records in the vector pipes (`core`, `vpipe`) | 7,200 | 9.1%, 53% | 6,545 | Large, but see below: remove the copy first |
| 4 | Records and operands in the scalar floating-point pipes (`core`) | 5,376 | 1.7%, 25% | 5,286 | Almost always idle; first stage's enable comes late, from the scheduler |
| 5 | Multiply and memory records (`core`) | 2,928 | 9.0%, 20% | 2,666 | As 4 |
| Last | Integer pipes, load and store pipes (`core`, `lsu`) | 6,792 | 24.8%, 45% | 5,106 | Busiest and most critical for clock speed: wait for timing figures |

- **Do 1 and 2 next.** Together they cover 10,056 registers, about two thirds of the pilot's size, with enables that come straight from
  registers. Nearly all are data that synthesis cannot remove.
- **For 3, 4 and 5, trim before gating.** One instruction record (`uop_t`) is 400 bits and moves down every pipe whole, including the
  address, predicted target and immediate that later stages may not use. `vpipe` also keeps a second copy of the record that `core` already
  holds (3,200 registers). Carrying only what is needed saves area as well, and may shrink these groups a lot.
- **Not covered:** arrays (caches, reorder buffer, queues, register files), which are written only when needed but may still be read
  every cycle, and blocks that were not examined: `ptw`, `vfred`, `decode_stage`, `csr`, `dcache`, `mem_dep_pred` and `rename`.

Before gating a group, check that nothing reads it while its valid bit is clear. Reading the source shows none for these groups; a
`CHECK=1` build, which puts random data in idle registers, is the real test.

## Open

- Power, area and clock speed need a synthesis tool ([EDA.md](../EDA.md)). Until then leave gating off by default.
- The switch from proxy to energy needs the event counters listed as a TODO in [SPEC.md](../SPEC.md).
