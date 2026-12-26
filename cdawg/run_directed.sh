#!/bin/bash
# The directed tests: sums that add to themselves (tb/fpsum.c), and vector loads that keep bytes of their old destination
# (tb/vkeep.c).  usage: run_directed.sh [simulator]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
T=$(mktemp -d); rc=0
for t in fpsum vkeep; do
  riscv64-unknown-elf-gcc -O2 -march=rv64gcv_zfh_zicsr -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-vectorize -Wl,-N,--no-warn-rwx-segments \
    -T bench/link.ld -o "$T/$t.elf" tb/$t.c && "${1:-build/Vcdawg_top}" "$T/$t.elf" > "$T/$t.out" 2>&1 || rc=1
  grep '^PASS\|^FAIL' "$T/$t.out" || { echo "FAIL $t: no result"; tail -2 "$T/$t.out"; rc=1; }
done
[ $rc = 0 ] && echo "directed tests: pass (fpsum, vkeep)" || echo "directed tests: FAIL"
exit $rc
