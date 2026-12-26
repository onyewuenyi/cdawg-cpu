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

**Since 2026-12-25 each copy has 1,223 registers, not 734.** The pipe now multiplies in its first stage and adds in its second, so
that a sum can follow itself after 2 cycles (SPEC.md, "Wider, and what was built instead"), and the product crosses a stage
boundary where the operands used to. The three gates are the same; the addend that arrives late has its own 64 AND gates, so a
copy has 256. The programs also take fewer cycles than on 2026-12-22, which raises every share. Measured again
(`make -C cdawg gating`, 90 of 90 gated runs identical to the ungated ones):

| Program | Big core, 24,460 registers | Small core, 14,676 registers |
|---|---|---|
| ai_fp32_blocked | 29.6% | 25.6% |
| ai_fp16 | 16.5% | 14.3% |
| ai_decode | 8.2% | 11.9% |
| matrix | 4.6% | 4.1% |
| the other 11 | 0% | 0% |
| mean of 15 | 3.9% | 3.7% |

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

## Second block: the vector pipes

Measured 2026-12-25 on the commit after `06d13cd6a`. Same switch (`GATING=1`); `GATE_VPIPE` in `ooo_pkg` switches the block by itself.

- Each `vpipe` has three groups: the operands and selects of V1 (777 registers), the results of V2 (614), and what an operation of four
  cycles takes along through V3 and V4 (588). The pipe with multiply, reductions and crypto has two more: results on their way to V4
  (512) and the three stages of `vcrypto` (384), whose operands are held at zero unless the operation is a crypto one. That is 4,854
  registers behind 8 gates in each core.
- Each pipe has its own valid bits, so a pipe without work is not clocked whatever the other does. V3 and V4 are clocked only for an
  operation of four cycles; one of two cycles never reaches them.
- What says that a stage holds something, and of what kind, stays on the free-running clock: 4 valid bits and 34 control bits a pipe.
- Registers that only carry a result computed in V1 (multiply, reductions, dot product, crypto) share one enable per chain: they exist
  for synthesis to move into the logic, and registers with different enables cannot be moved past each other. Whether synthesis then
  does so is unavailable.
- The copy of the instruction record that each pipe held, four of 401 bits, is gone: a pipe keeps 15 bits of it and the control
  above. That is a removal, not gating, and is not counted in any figure here.

| Program | Big core, 4,854 registers | Small core, 4,854 registers |
|---|---|---|
| ai_fp32_blocked | 60.0% | 32.9% |
| ai_fp16 | 35.5% | 26.0% |
| ai_decode | 31.8% | 27.6% |
| the other 12 | 0% | 0% |
| mean of 15 | 8.5% | 5.8% |

Measured again on 2026-12-25 after the same programs had become shorter, with as much work in the pipes: big core 78.1%, 54.6%
and 46.8%, mean 12.0%; small core 36.3%, 26.3% and 36.3%, mean 6.6%.

Share of cycles in which the registers need a clock (proxy, as above). By group on the big core in ai_decode: V1 and V2 42%, V3 and V4
21%, results on their way 27%, crypto 0%. In the small core's ai_fp32_blocked run one pipe needs a clock in 77% of cycles and the
other in 8%. The count includes the upper results of the pipe without multiply, which are constant.

| Check | Result |
|---|---|
| Retired instructions and their cycles, 15 benchmarks, three gated builds of each core | 90 of 90 runs identical to ungated |
| Cycle counts with gating off (the ungated logic was rewritten too) | identical to the baseline, 30 runs |
| Vector and vector-crypto architecture tests, 17 suites, with gating, assertions and random idle data | 1,487 of 1,487 (big), 1,487 of 1,487 (small) |
| The same with latch-based gates | 1,487 of 1,487 (big), 1,487 of 1,487 (small) |
| Random vector programs against Sail, with gating, assertions and random idle data | 20 of 20 (big), 20 of 20 dense ones (small) |

On the big core with latches, the log counted 1,486: the pass line of `Zve32x-vlseg3e32ff.v-00` was merged with a line of another
simulator writing to the same log. Run alone it passes, in the same 62,552 cycles. The benchmarks hold no vector crypto, so only the
architecture tests exercise that gate and the isolation in front of it.

The first version was reviewed against the checklist in `.claude/skills/review-power-rec` by a reviewer that saw only the diff. It
found no wrong value and three things to change, all done: bits that say what kind of operation a stage holds were inside the gated
groups; each stage of a result chain had its own enable, which would have stopped synthesis moving those registers; and V3 and V4
were clocked for operations of two cycles.

Cost: 8 clock gates and 384 AND gates on the crypto operands in each core, 2 flops of enable logic, no cycles (measured). Area, clock
speed and power: unavailable.

**Measured again on 2026-12-26,** after the big core became 8 wide and the small one 4 (SPEC.md, "Wider after all"): 96 of 96 gated runs
identical to the ungated ones, over the 16 programs that the set has now. No enable was changed. The programs are shorter again, with as much
work in the pipes, so the shares rise. In the big core the second vector pipe multiplies too and holds 512 more registers of results
on their way to V4, so the vector pipes have 5,366 gated registers there, behind 9 gates, and still 4,854 behind 8 in the small core.

| Program | Floating point, big (24,460) | small (14,676) | Vector pipes, big (5,366) | small (4,854) |
|---|---|---|---|---|
| ai_fp32_blocked | 30.0% | 29.2% | 78.9% | 41.1% |
| ai_fp16 | 16.8% | 15.5% | 57.0% | 28.4% |
| ai_decode | 11.1% | 16.4% | 60.7% | 49.6% |
| matrix | 4.8% | 5.4% | 0.0% | 0.0% |
| the other 12 | 0% | 0% | 0% | 0% |
| mean of 16 | 3.9% | 4.2% | 12.3% | 7.5% |

## What to gate next

The big core had 82,346 registers outside arrays of 16 or more entries when this was measured (from the source; synthesis will
remove unused ones), before the floating-point pipes grew by 489 registers a copy, and before the core became wider on 2026-12-26. The
groups below are clocked every cycle today although a valid bit already says when they hold something. Mean and highest share are over
the same 15 benchmarks, measured with counters in a scratch copy of the RTL. "Idle" is registers times the share of cycles without need.

| Order | Group | Registers | Clock needed: mean, highest | Idle (proxy) | Why this place |
|---|---|---|---|---|---|
| 1 | L2 response pipe, 9 of its 10 stages (`l2`) | 4,680 | 2.8%, 13% | 4,549 | Simplest: wide data, and each stage's enable is the valid bit in the stage before it |
| done | Vector pipe data, V1 to V4, with crypto (`vpipe`, `vcrypto`) | 4,854 | 8.5%, 60% | 4,442 | Built: see above. The figures in this row are those measured after it |
| 3 | Instruction records in the vector pipes (`core`) | 7,200, of which the 3,200 in `vpipe` are now gone | 9.1%, 53% | 6,545 | Trim first, see below |
| 4 | Records and operands in the scalar floating-point pipes (`core`) | 5,376 | 1.7%, 25% | 5,286 | Almost always idle; first stage's enable comes late, from the scheduler |
| 5 | Multiply and memory records (`core`) | 2,928 | 9.0%, 20% | 2,666 | As 4 |
| Last | Integer pipes, load and store pipes (`core`, `lsu`) | 6,792 | 24.8%, 45% | 5,106 | Busiest and most critical for clock speed: wait for timing figures |

- **Do 1 next.** Its enables come straight from registers, and nearly all of it is data that synthesis cannot remove.
- **For 3, 4 and 5, trim before gating.** One instruction record (`uop_t`) is 400 bits and moves down every pipe whole, including the
  address, predicted target and immediate that later stages may not use. Carrying only what is needed saves area as well, and may shrink
  these groups a lot.
- **Not covered:** arrays (caches, reorder buffer, queues, register files), which are written only when needed but may still be read
  every cycle, and blocks that were not examined: `ptw`, `vfred`, `decode_stage`, `csr`, `dcache`, `mem_dep_pred` and `rename`.

Before gating a group, check that nothing reads it while its valid bit is clear. Reading the source shows none for these groups; a
`CHECK=1` build, which puts random data in idle registers, is the real test.

## Open

- Power, area and clock speed need a synthesis tool ([EDA.md](../EDA.md)). Until then leave gating off by default.
- The switch from proxy to energy needs the event counters listed as a TODO in [SPEC.md](../SPEC.md).
