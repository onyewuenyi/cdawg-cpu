#!/bin/bash
# Cycles, instructions per cycle and mispredictions of each kernel.  usage: run_kernels.sh [simulator]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")/.." || exit 1
SIM=${1:-build/Vcdawg_top}; T=$(mktemp -d); rc=0
for k in 0 1 2 3 4 5 6; do
  riscv64-unknown-elf-gcc -O2 -DK=$k -march=rv64gc_zba_zbb_zicsr -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-loop-distribute-patterns \
    -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$T/k$k.elf" bench/kernels.c || exit 1
  "$SIM" +stats +max=5000000 "$T/k$k.elf" > "$T/k$k.txt" 2>&1 &
done; wait
printf '%-18s %9s %6s %8s\n' kernel cycles IPC mispred
for k in 0 1 2 3 4 5 6; do
  grep -q ^PASS "$T/k$k.txt" || { echo "kernel $k: $(grep -m1 FAIL "$T/k$k.txt")"; rc=1; continue; }
  awk -v m="$(awk '/mispredicts/{print $2}' "$T/k$k.txt")" '/cycles .* instructions/{c=$(NF-3); i=$(NF-1); n=$0; sub(/ [0-9]+ cycles.*/,"",n); printf "%-18s %9d %6.2f %8d\n", n, c, i/c, m; exit}' "$T/k$k.txt"
done
[ -n "$KEEP" ] && cp "$T"/k*.txt "$KEEP"
exit $rc
