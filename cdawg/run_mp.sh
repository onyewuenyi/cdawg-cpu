#!/bin/bash
# Four cores: bench/mp.c with several seeds and memory latencies.  Every load and store is judged by the checking models too.
# SIM: four small cores unless it names others, such as build-mixed-quad/Vcdawg_top
# usage: [SIM=sim] [N=rounds] [IRQ=1] run_mp.sh [first seed] [count]      IRQ=1: with random interrupts on all cores, as in run_irq.sh
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
export SIM=${SIM:-build-small-quad/Vcdawg_top} N=${N:-50} T; T=$(mktemp -d); s=${1:-1} n=${2:-8}
one() {
  riscv64-unknown-elf-gcc -O2 -march=rv64gcv_zicsr_zifencei -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -static -Wl,-N,--no-warn-rwx-segments \
    -T bench/link.ld -DN="$N" -DSEED="$1" -o "$T/$1.elf" bench/mp.c && "$SIM" +max=20000000 +lat=$((1 + $1 * 37 % 200)) ${IRQ:+"+irq=$1@$T/handler"} "$T/$1.elf" > "$T/$1.log" 2>&1
  grep -q ^PASS "$T/$1.log" || { echo "FAIL seed $1:"; tail -4 "$T/$1.log"; }; }
export -f one
[ -z "$IRQ" ] || ./run_irq.sh handler "$T/handler" || exit 1; export IRQ
seq "$s" $((s + n - 1)) | xargs -P "${JOBS:-8}" -I{} bash -c 'one {}'
p=$(grep -l ^PASS "$T"/*.log 2>/dev/null | wc -l | tr -d ' ')
echo "four cores: $p of $n pass, $(cat "$T"/*.log | sed -n 's/^PASS.* inst=\([0-9]*\).*/\1/p' | paste -sd+ - | bc) instructions checked (seeds $s.., rounds $N, $T)${IRQ:+", $(cat "$T"/*.log | awk '/^  interrupts/ {n += $2; if ($6 > w) w = $6} END {print n " interrupts, the longest wait " w " cycles"}')"}"
[ "$p" -eq "$n" ]
