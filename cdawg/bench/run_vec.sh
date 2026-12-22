#!/bin/bash
# Data-parallel loops: scalar code, then vector code.  usage: run_vec.sh [simulator]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")/.." || exit 1
SIM=${1:-build/Vcdawg_top}; T=${KEEP:-$(mktemp -d)}; rc=0; X=zba_zbb_zicsr
for k in 0 1 2 3 4 5; do for m in s v; do
  A=rv64gc_$X; [ $m = v ] && A=rv64gcv_$X
  riscv64-unknown-elf-gcc -O3 -ffast-math -DK=$k -march=$A -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-loop-distribute-patterns \
    -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$T/$k$m.elf" bench/vec.c || exit 1
  "$SIM" +stats +max=5000000 "$T/$k$m.elf" > "$T/$k$m.txt" 2>&1 &
done; done; wait
printf '%-20s %9s %9s %7s\n' loop scalar vector ratio
for k in 0 1 2 3 4 5; do
  for m in s v; do grep -q ^PASS "$T/$k$m.txt" || { echo "loop $k$m: $(grep -m1 FAIL "$T/$k$m.txt")"; rc=1; continue 2; }; done
  c() { awk '/cycles .* instructions/{print $(NF-3); exit}' "$1"; }
  n=$(sed -n 's/ [0-9]* cycles [0-9]* instructions//p' "$T/${k}s.txt" | head -1); s=$(c "$T/${k}s.txt"); v=$(c "$T/${k}v.txt")
  printf '%-20s %9d %9d %6.2fx\n' "$n" "$s" "$v" "$(echo "scale=4; $s/$v" | bc)"
done
exit $rc
