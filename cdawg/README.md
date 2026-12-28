# CDAWG out-of-order core

A superscalar, out-of-order RV64 core that lives beside CORE-V-Wally's 5-stage pipeline. Wally itself is
unchanged except for an optional TAGE predictor (`BPRED_TYPE = BP_TAGE`, configurations `tage_rv64gc` and `tage_rv32gc`).

CoreMark takes 125,647 cycles, against 482,759 on Wally's rv64gc running the same program. The table describes the default (big)
core; [SPEC.md](SPEC.md) compares it with the 6-wide mid-size one and the 4-wide small one.

**ISA today:** RV64IMAFDC (RV64GC), Zfh, Zfa, Zba, Zbb, Zbc, Zbs, Zcb, Zicond, Zicsr, Zicntr, Zihpm, Zifencei, Sstc,
Zabha, Zawrs, Zimop, Zcmop, Zicbom, Zicboz, Zicbop,
V (128-bit registers, 64-bit elements), Zvfh, Zvbb, Zvbc, Zvkg, Zvkned, Zvknha/b, Zvksed, Zvksh,
M/S/U modes, the hypervisor extension (H, with the Sh\* pieces RVA23 asks for), Sv39/Sv48/Sv57 and their x4 forms, Svade, Svadu, Svpbmt, Svinval, Svnapot, Svvptc, 16 PMP entries,
Ssnpm, Smnpm, Smmpm (pointer masking, 7 and 16 bits), Smstateen, Ssstateen, Sscofpmf. Misaligned loads and stores are handled in hardware.

## Pipeline

`F2 predict+fetch | F3 align | decode | rename/dispatch | select | operand read | execute | ... | commit`

| | |
|---|---|
| Fetch | two 32-byte blocks of a page per cycle: consecutive ones, or a block and the target of the taken branch that ends it; 32 KiB 8-way I-cache, fetch target queue of 128 blocks (64 on the mid-size core, 32 on the small one), no bubble on predicted-taken branches |
| Prediction | 4 branches per 32-byte block, 5 in some: 4K-entry BTB, 6-table TAGE on a 200-bit path history, 2-table history-based indirect-jump predictor, 32-entry return stack |
| Rename | 8 wide (6 on the mid-size core, 4 on the small one, from decode to commit), 512 physical registers shared by integer and floating point, 64 branch checkpoints (one-cycle recovery), each returned once its branch and the older ones have executed; register moves (vector registers too) and zeroing are done here, without a scheduler entry, and so are constants (lui, auipc, li, the link of a jal, lui+addi), nops, direct jumps and a `vsetvli` that keeps the length |
| Window | reorder buffer of 128 groups of up to 4 instructions, with a 512-entry log of the registers they write; 128 loads, 64 stores, 8-wide commit |
| Schedulers | a queue of 48 entries for each pair of ALUs, which take its two oldest ready operations; 24 for multiplies and divides; 32 for each of 4 memory ports (3 on the smaller cores); shared queues of 32 for store data, 48 for floating point and 32 for the vector pipes; oldest ready first; dependents of a load are woken before its hit is confirmed. An instruction whose scheduler is full waits in a dispatch buffer in front of it (16 or 32 entries, no wake-up logic) while rename goes on |
| Execute | 6 ALU (4 on the mid-size and small cores; 2 of them branch), 1 port for multiply and divide, 3 loads (2 on the smaller cores; a load does the add or shift-and-add before it itself, if they are renamed together), 1 store address (of one store, or of two neighbours from one base register), 2 store data per cycle; 2 floating-point pipes (4 cycles; the sum of a multiply-add, add or subtract reaches the next one that adds to it after 2) + divide/square root, built from Wally's FPU units |
| Vector | renamed and out of order: 256 physical registers of 128 bits, 2 pipes, a register group split into 128-bit pieces at decode. Both pipes: integer and logic (2 cycles), multiply and int8 dot product (4, but a sum that adds to itself follows itself after 2), floating point of 16, 32 and 64 bits with widening, narrowing and conversions (4). One of them: permutes (2), reductions and crypto (4). On the two smaller cores one pipe does floating point and the other multiplies. Floating-point sums over a vector: a unit of its own, in element order, four at a time, one element each per 4 cycles. 16-byte loads and stores use the scalar memory ports |
| Vector, uncommon | strided, indexed, segment and fault-only-first memory; divide and square root; fixed point: one at a time at the head of the reorder buffer, one element per cycle |
| Memory | speculative loads with violation detection, store forwarding; a load that has collided waits for that store only, or from the nearest one on if it varies, and stops waiting when it proves needless; a store asks for the line it will write as soon as its address is known, not when it is the oldest; two stores in a row are written at once if they fit into 16 bytes of a line; a vector load starts without the old value of its destination and waits for it only if it keeps bytes of it |
| Translation | address-space tags; 32-entry instruction and 64-entry data TLBs, 2,048-entry second level, hardware page walker with 4 data walks and 1 instruction walk under way at once. For a guest, the TLBs hold the finished two-stage translation, tagged with the virtual-machine number |
| L1D | 32 KiB 8-way, 64 outstanding misses (32 on the mid-size core, 16 on the small one), PC-indexed stride prefetcher that keeps each load as far ahead as it needs |
| L2 | 512 KiB 8-way, 64 outstanding misses (32 on the smaller cores), 8-stream prefetcher, 12 to 48 lines ahead (24 on the smaller cores). Both prefetchers go on across 4 KiB where the page is larger |
| Four cores (`CORES=4`) | of the big or the small size, two of each (`TIER=mixed`), or one big, one mid-size and two small (`TIER=three`), sharing a 4 MiB L2 with a directory that keeps their L1 data caches coherent; 8 streams for each core |

## Use

Setting up a new machine or a cloud session: [SESSIONS.md](SESSIONS.md). Working on the core with Claude Code: [CLAUDE.md](CLAUDE.md).
Which file holds what: [docs/fub_map.md](docs/fub_map.md).

    git submodule update --init ../addins/berkeley-softfloat-3   # used by the checking model
    source ../cdawg-env.sh
    make                         # build the simulator (Verilator)
    make TIER=small              # the 4-wide version, in build-small; run scripts take SIM=build-small/Vcdawg_top
    make TIER=mid                # the 6-wide version, in build-mid
    make CORES=4 TIER=small      # four coherent small cores, in build-small-quad; THREADS=4 as well for long runs
    make TIER=mixed              # two big and two small ones, in build-mixed-quad
    make TIER=three              # one big, one mid-size and two small ones, in build-three-quad
    make mp                      # their test; ./run_scale.sh measures how much faster four are
    make irq                     # interrupts at random moments, on the three sizes and on four cores
    make CHECK=1 B=build/check   # also checks, whenever the core is empty, that no register is lost or freed twice
    make lint | smoke | cycles | regress   # checks, quickest first; what each does and how long it takes: CLAUDE.md
    ./run_tests.sh [suite ...]   # riscv-arch-test, all suites
    ./run_random.sh SEED COUNT LATENCY
    ./run_vrandom.sh SEED COUNT LATENCY   # random vector programs, compared with Sail, one instruction at a time
    GEN=vflow ./run_vrandom.sh ...        # the same with dense code: loops, mispredicted branches, overlapping stores, faults
    ./run_irq.sh SEED COUNT      # random programs, vector programs and benchmarks, interrupted at random moments; IRQ=1 ./run_mp.sh: four cores
    ./run_vdot.sh                # the draft dot-product instructions against plain C
    ./run_directed.sh            # directed tests: sums that add to themselves; vector loads that keep part of their old register; pairs of stores; interrupts
    bench/run_vec.sh             # six loops, scalar against vector
    bench/run_mem.sh             # memory kernels, prefetchers on and off
    bench/run_kernels.sh         # sort, tree search, interpreter, sieve, matrix multiply, string scan, integer chains
    bench/run_ai.sh              # prefill, decode, attention, embedding lookup, tokenizer, graph search, and what limits each (about 2 minutes)
    build/Vcdawg_top [+stats] [+trace=N] [+lat=N] [+nopf] [+nocheck] prog.elf

To rebuild the architecture tests after changing the ISA, edit `MISSING` in `make_act_config.py`, run it, then in
`../addins/riscv-arch-test` run `mise exec -- make CONFIG_FILES=$WALLY/cdawg/act/test_config.yaml`.

Every committed instruction is compared with an independent C++ model (`tb/iss.h`), which
computes scalar floating-point results and flags with Berkeley SoftFloat and walks the page tables itself. It also follows traps
(`tb/trap.h`): which interrupt has to be taken and how soon, where the core goes on after a trap and after the return from it, what the
trap registers hold, and that a device sees each access once. Whether an access is permitted is not modelled; the architecture tests
cover that. Vector results are not modelled either: the architecture tests check them, and `run_vrandom.sh` compares whole random
programs with Sail. What other CSRs and devices return is taken from the RTL, so that is covered only by the architecture tests.

## Performance counters

Each of `mhpmcounter3` to `mhpmcounter31` can count one of these; write its number to the matching `mhpmevent`. Bits 58 to 63 of that
register filter by mode and hold the overflow flag, as Sscofpmf defines.

| Number | Event | Number | Event |
|---|---|---|---|
| 0x101 | fences | 0x106 | branches committed |
| 0x102 | instruction cache misses | 0x107 | loads committed |
| 0x103 | data cache misses | 0x108 | stores committed |
| 0x104 | branch mispredictions | 0x109 | instruction TLB misses that filled |
| 0x105 | loads replayed for ordering | 0x10a | data TLB misses that filled |

## Draft dot-product instructions

`vdot4a`, `vdot4au`, `vdot4asu` and `vdot4aus` add four products of bytes to each 32-bit element, as in draft 0.1 of
[Zvdot4a8i](https://github.com/riscv/riscv-dot-product). The draft is not ratified and its encodings are reserved in the ratified
standard, so they trap until machine mode sets bit 0 of the custom CSR 0x7c0. The compiler and Sail used here do not know them:
`bench/ai.c` uses raw encodings, and `run_vdot.sh` is their only test.

## Known limits

- **No clock estimate.** Everything measured is per clock. Yosys has been used only for relative logic depth (levels of 6-input
  LUTs, no wires or cell library): 64-bit Kogge-Stone adder 14, PMP check 16, one data-TLB port 29, one 32-entry scheduler queue 20,
  the loop from wake-up to wake-up in the queue of a pair of ALUs 18 (14 in a queue for one).
  The load cycle does translation, tag match, store-queue search and data selection together, so it is probably longer.
  Loads that absorb an add make the address adder take three inputs, one of them shifted.
  The addend of a floating-point sum can come from another pipe's result register straight into the second stage's adder.
  Several paths are written for clarity, not frequency: next-fetch selection, the age-matrix schedulers, the load/store queue searches, and single-cycle store-drain tag lookup.
- Fetch follows two taken branches per cycle only if the first one stays in its 4 KiB page and the two blocks are in different cache banks
  (or are the same block). The small core follows one. The second branch needs a second read port on the I-cache tags and on the
  predictor tables, or copies of them; that cost has not been measured.
- The uncommon vector instructions in the table above are slow, and block later vector instructions while they run.
- A vector access that faults, or that touches a device, is run again one element at a time, so its trap is exact.
- Vector elements that a program marks as agnostic are filled with ones, as the standard allows. Sail keeps their old value; the
  simulator's `+vund` option does the same, for comparisons.
- Linux boots to a shell and runs a command (`run_linux.sh linux/image`), and passes a stress test and CoreMark there. The
  longest run was about 140 million cycles, under five seconds at 30 MHz. It also boots on four small cores, and on two big and two
  small ones, and passes the stress test on both.
- Four cores: no ECC. The instruction caches are not kept coherent, as the standard allows: code written by
  another core is seen after FENCE.I.
- Pages that Svpbmt marks as uncached are read and written one access at a time, from the head of the reorder buffer. Atomics,
  cbo.zero and misaligned accesses to them fault. Prefetch instructions and the Zawrs waits do nothing.
- Hypervisor: no guest external interrupts (GEILEN is 0). HLV, HLVX and HSV run one at a time at the head of the reorder buffer.
  HFENCE.GVMA empties the TLBs. A guest TLB miss takes 15 (Sv39) to 35 (Sv57) page-table reads, as the walker keeps no partial translations.
- Not yet connected to Wally's uncore; the harness models memory and devices.

## Roadmap

See [SPEC.md](SPEC.md) for the full target, what exists, and the order of work, and [EDA.md](EDA.md) for what can be measured
with and without chip-design tools.
