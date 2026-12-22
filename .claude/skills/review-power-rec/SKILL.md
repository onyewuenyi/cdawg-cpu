---
name: review-power-rec
description: Checklist for any clock-gating, operand-isolation or enable change in the CDAWG RTL. Use before committing such a change, or to judge a proposed one.
---

# Review a power change

Answer every item with FILE:LINE evidence. One failure blocks the change.

## a. Functional safety
- **NaN-boxing:** 16- and 32-bit values stay boxed with ones in 64-bit registers and on every bypass.
- **fflags are sticky:** flags accrue once per retired instruction. A gated flag register must not repeat or lose an old value.
- **frm:** dynamic rounding uses the mode the instruction was issued with. Check that a late use of `frm` still sees it.
- **mstatus.FS and VS:** a gated unit must not hide a write that marks the state dirty, nor cause one.
- **Vector:** tail and mask elements, agnostic (all ones here) or undisturbed (old value); `vl` = 0; `vstart` not 0.

## b. The enable is complete
It must be on in every cycle in which any flop of the group has to change:
- the normal case, back to back operations, and a bubble between them
- flush and kill (`dead()`, `cf`, `kill`), including an operation killed halfway
- release of a stall, or of a held issue port
- reset
- Valid and control flops stay on the free-running clock.

Also: does anything read the group's registers while they are idle? Bypass networks and wake-up often do.

## c. Enable timing
The enable must settle before the clock's rising edge (the latch is open while the clock is low). Say how many logic levels it has
and where it starts. An enable that comes from this cycle's select or address logic is suspect.

## d. No double counting
Is the group, or its clock, already gated or enabled? Savings may be claimed once.

## e. Cost
Clock gates added, enable logic, extra ports, and what must be verified. A group of only a few flops is rarely worth a gate.

## f. Nothing visible changed
With gating on and off: identical retired trace and identical total cycles, on both cores. Show the commands and their output.
