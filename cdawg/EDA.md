# What can be done with and without EDA tools

This is a personal project with no Synopsys or Cadence licence and no foundry library, so the plan uses the first two columns.

| Question | No EDA tool | Open tools | Commercial tools (not available here) |
|---|---|---|---|
| Is it correct? | Verilator, the checking model, architecture tests, random programs | Yosys-based formal checks of small blocks | Questa or VCS coverage, JasperGold, ImperasDV lockstep |
| How many cycles? | yes: CoreMark, `bench/`, the `+stats` stall breakdown | - | - |
| Where is the slow path? | reading the RTL | Yosys LUT depth (used so far); OpenROAD timing with an open cell library | Fusion Compiler or Genus, signed off in PrimeTime or Tempus |
| Clock speed | no | relative to stock CVW run through the same flow; not a real chip's MHz | yes, with a foundry library |
| Logic area | no | Yosys or OpenROAD with Nangate45 or ASAP7 | yes, with a foundry library |
| Memory area and energy | storage bits by arithmetic | CACTI | foundry memory compilers |
| Energy per instruction | event counts times published energy costs: relative only | the same counts with costs from synthesized blocks; OpenSTA power from simulated activity | PrimePower or Voltus |
| Layout | no | OpenROAD, block by block | Fusion Compiler or Innovus |
| Real hardware | no | open FPGA flows for some devices | Vivado or Quartus; free editions cover smaller devices |

Installed so far: Verilator, Yosys, sv2v. Still needed for timing: OpenROAD and a cell library.

Limits to remember:

- Open tools will probably understate clock speed: synthesis does not see wire delays, and wide adders and selects are mapped less well.
- The 96-entry scheduler did not finish in Yosys within a limit of about 4.5 minutes. That was our limit, not a proven one.
- If the big core does not run whole, add up its blocks plus a margin and take the clock from the slowest. That misses the wires
  between blocks, so give a range.
- The register file (512 entries, about 24 read and 13 write ports) and the load stage are the first blocks to time.
- The branch predictors hold about 100 KB, three times the instruction cache, so they have to justify their energy.
