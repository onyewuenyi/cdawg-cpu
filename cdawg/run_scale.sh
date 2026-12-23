#!/bin/bash
# How the work in bench/scale.c speeds up from one core to four.  usage: [SIM=four-core sim] run_scale.sh     (2 to 5 minutes)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
SIM=${SIM:-build-small-quad/Vcdawg_top}; T=$(mktemp -d)
for h in 1 4; do
  riscv64-unknown-elf-gcc -O2 -DH=$h -march=rv64gc_zba_zbb_zicsr -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -static -Wl,-N,--no-warn-rwx-segments \
    -T bench/link.ld -o "$T/$h.elf" bench/scale.c || exit 1
  "$SIM" +max=20000000 +harts=$h "$T/$h.elf" > "$T/$h" 2>&1 &
done; wait
grep -q ^PASS "$T/1" && grep -q ^PASS "$T/4" || { tail -3 "$T/1" "$T/4"; exit 1; }
paste -d' ' "$T/1" "$T/4" | awk 'NF == 4 && $1 == $3 {printf "%-8s one core %8d   four cores %8d   speedup %.2f\n", $1, $2, $4, $2 / $4}'
