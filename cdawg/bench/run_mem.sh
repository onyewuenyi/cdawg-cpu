#!/bin/bash
# Memory kernels with the data prefetchers on and off.  usage: bench/run_mem.sh [memory latency]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")/.." || exit 1
L=${1:-100}; D=$(mktemp -d); NAMES=("sequential triad" "256-byte stride" "random, independent" "random, dependent" "random, 4K pages")
for k in 0 1 2 3 4; do
  riscv64-unknown-elf-gcc -O2 -DK=$k -march=rv64imac_zicsr_zba_zbb_zbs -mabi=lp64 -mcmodel=medany -nostdlib -ffreestanding \
    -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$D/$k.elf" bench/mem.c || exit 1
  build/Vcdawg_top +lat="$L" "$D/$k.elf" > "$D/$k.on" 2>&1 &
  build/Vcdawg_top +lat="$L" +nopf "$D/$k.elf" > "$D/$k.off" 2>&1 &
done
wait
printf '%-22s %12s %12s\n' "kernel (cycles)" "prefetch on" "off"
for k in 0 1 2 3 4; do
  grep -q ^PASS "$D/$k.on" && grep -q ^PASS "$D/$k.off" || { echo "kernel $k failed"; cat "$D/$k.on"; continue; }
  printf '%-22s %12s %12s\n' "${NAMES[$k]}" "$(head -1 "$D/$k.on")" "$(head -1 "$D/$k.off")"
done
