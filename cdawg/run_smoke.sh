#!/bin/bash
# A quick check of the big core: a sample of the architecture tests, a few random programs, some of them with random interrupts, and the
# directed tests.  usage: [SIM=..] run_smoke.sh
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
export SIM=${SIM:-build/Vcdawg_top}
E=../addins/riscv-arch-test/work/cdawg/elfs; T=$(mktemp -d); rc=0
{ for s in I M F D Interrupts; do find $E/*/$s -name '*.elf' 2>/dev/null; done | sort | awk 'NR % 5 == 1'
  for s in V Zvfh S H Sm; do find $E/*/$s -name '*.elf' 2>/dev/null | sort | awk 'NR % 12 == 1'; done; } > "$T/list"
./run_elfs.sh < "$T/list" > "$T/log" 2>&1
n=$(wc -l < "$T/list" | tr -d ' ') p=$(grep -c ^PASS "$T/log")
grep ^FAIL "$T/log" | head; echo "architecture tests: $p of $n pass, $(grep -c "(earlier run)" "$T/log") of them in an earlier run"
[ "$n" -gt 0 ] && [ "$p" -eq "$n" ] || rc=1
./run_random.sh 1 16 60 || rc=1
GEN=vflow ./run_vrandom.sh 1 8 60 || rc=1
SET="crc32 ai_fp16 sort interpreter matrix" ./run_irq.sh 1 9 || rc=1
./run_directed.sh "$SIM" > "$T/directed" 2>&1 && tail -1 "$T/directed" || { grep FAIL "$T/directed"; rc=1; }
./run_linux.sh test > "$T/boot" 2>&1 && echo "boot path: pass" || { echo "boot path: FAIL"; tail -5 "$T/boot"; rc=1; }
[ $rc = 0 ] && echo "smoke: pass" || echo "smoke: FAIL"
exit $rc
