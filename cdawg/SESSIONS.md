# Working on CDAWG from a local or a cloud Claude Code session

Both work. Everything needed is in the repository except the tools, which each machine installs for itself.

| | Local (macOS) | Cloud (Linux) |
|---|---|---|
| Environment | `source cdawg-env.sh` | adapt `cdawg-env.sh`, or set `WALLY`, `RISCV` and `PATH` the same way |
| Tools | Homebrew, linked from `.toolchain/bin` | install them in the session; `.toolchain/` is not in git |
| Building the Linux image | needs Docker, and ties up the machine | Buildroot runs directly, so Docker may not be needed |
| Claude's memory notes | kept on that machine | not available; the rules are in `CLAUDE.md` and `cdawg/CLAUDE.md` |
| Best for | everyday core work | the Linux boot and other long builds |

## Setting up a new machine

1. Verilator 5.x (5.054 was used) and a `riscv64-unknown-elf` GCC (16.2 was used; older ones may not know every extension).
2. `git submodule update --init addins/berkeley-softfloat-3 addins/riscv-arch-test`. SoftFloat is needed to build the simulator,
   the other for the architecture tests. CoreMark also needs `addins/coremark`.
3. To rebuild the architecture tests: Sail (0.17.1 was used) and mise. See [README.md](README.md). Built tests are not in git.
4. Run `make -C cdawg smoke` before changing anything, to confirm the setup works, and `make -C cdawg cycles`, whose numbers must match.
5. Start Claude Code at the repository root, not in `cdawg/`: the shared settings, permissions and lint hook load only from there.

## Booting Linux: what to expect in the cloud

- **Network:** Buildroot downloads from many sites, so the session's network settings must allow that.
- **Time and disk:** it is a long build that takes many gigabytes. Check the session's limits, and save the finished image somewhere
  permanent.
- **Simulator:** ready. `cdawg/run_linux.sh folder` boots `fw_jump.bin` and `Image` from a folder with `cdawg/linux/cdawg.dts`, logs in and
  runs a command. `cdawg/run_linux.sh test` checks the same path in seconds with a small firmware. Needs `dtc`.
- **Speed:** about 50,000 cycles per second on the Mac used so far (measured), so a boot probably takes hours (estimate). The debug
  options in Wally's `linux.config` (`DEBUG_PAGEALLOC`, `DEBUG_VM` and others) make it longer. `Image` must stay under 32 MiB.

Prompt to start the session:

```text
Repo: onyewuenyi/cdawg-cpu, branch main. Read CLAUDE.md, cdawg/CLAUDE.md, cdawg/SESSIONS.md, cdawg/README.md and cdawg/SPEC.md first.

Goal: boot Linux on the CDAWG core in simulation.
1. Set up the tools and submodules as in cdawg/SESSIONS.md. Build cdawg/ and run run_random.sh and
   bench/run_kernels.sh to confirm the setup works before changing anything.
2. Build fw_jump.bin and Image from linux/ with Buildroot (wally_defconfig).
3. Boot them with cdawg/run_linux.sh and fix what breaks. Every instruction is checked against the model unless OPTS=+nocheck.
4. Rebuild the architecture tests (see cdawg/README.md). All 4,591 must still pass.
```

## Switching between sessions

- Use one session at a time on `main`, so that they do not push over each other.
- Before leaving a session, commit and push. When coming back to the other, run `git pull` first.
