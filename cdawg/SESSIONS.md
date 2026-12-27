# Working on CDAWG from a local or a cloud Claude Code session

Both work. Everything needed is in the repository except the tools, which each machine installs for itself.

| | Local (macOS) | Cloud (Linux) |
|---|---|---|
| Environment | `source cdawg-env.sh` | adapt `cdawg-env.sh`, or set `WALLY`, `RISCV` and `PATH` the same way |
| Tools | Homebrew, linked from `.toolchain/bin` | install them in the session; `.toolchain/` is not in git |
| Building the Linux image | `linux/build_image.sh`, needs Docker | the same, if the session has Docker |
| Claude's memory notes | kept on that machine | not available; the rules are in `CLAUDE.md` and `cdawg/CLAUDE.md` |
| Best for | everyday core work | long builds and regressions |

## Setting up a new machine

1. Verilator 5.x (5.054 was used) and a `riscv64-unknown-elf` GCC (16.2 was used; older ones may not know every extension).
2. `git submodule update --init addins/berkeley-softfloat-3 addins/riscv-arch-test`. SoftFloat is needed to build the simulator,
   the other for the architecture tests. The benchmarks need `addins/coremark` and `addins/embench-iot`.
3. To rebuild the architecture tests: Sail (0.17.1 was used) and mise. See [README.md](README.md). Built tests are not in git.
4. Run `make -C cdawg smoke` before changing anything, to confirm the setup works, and `make -C cdawg cycles`, whose numbers must match.
5. Start Claude Code at the repository root, not in `cdawg/`: the shared settings, permissions and lint hook load only from there.

## Booting Linux

1. `cdawg/linux/build_image.sh` builds `fw_jump.bin` and `Image` into `cdawg/linux/image` (not in git) in a Docker container limited to
   4 CPUs. Needs `addins/coremark`. It downloads about 160 MB of sources and Debian's cross compiler, and took 98 seconds the first time.
2. `cdawg/run_linux.sh linux/image` boots it, logs in and runs a command: 7.5 minutes on the big core, 5.5 on the small one
   (`SIM=build-small/Vcdawg_top`), with every instruction checked. Needs `dtc`. On four small cores it took 25 minutes:
   `make -C cdawg TIER=small CORES=4 THREADS=4`, then `SIM=build-small-quad-t4/Vcdawg_top`. Two big and two small: `TIER=mixed THREADS=4`,
   `build-mixed-quad-t4`, 30 minutes or more. Run nothing else beside them: four threads that wait for each other slow down many times.

`CMD="workload stress" cdawg/run_linux.sh linux/image` boots and runs `linux/stress.c` instead: task switches, page faults, copy on write, signals,
threads, code written at run time. `CMD="workload coremark"` runs CoreMark; `CMD=workload` both. The command fails if a check does.

`cdawg/run_linux.sh test` checks the boot path in seconds with a small firmware. To boot Wally's own Buildroot image (`linux/`) instead, put
its `fw_jump.bin` and `Image` in a folder and name that. It has not been tried; its debug options make it slower, and `Image` must
stay under 32 MiB.

## Switching between sessions

- Use one session at a time on `main`, so that they do not push over each other.
- Before leaving a session, commit and push. When coming back to the other, run `git pull` first.
