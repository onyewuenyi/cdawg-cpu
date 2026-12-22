#!/bin/bash
# Cycles and instructions of the benchmarks on both cores, compared with docs/baseline_cycles.txt.  usage: [UPDATE=1] run_cycles.sh [big] [small]
# A change that should not affect timing must print no difference.  UPDATE=1 records new numbers, for a change that should.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
B=${1:-build/Vcdawg_top} S=${2:-build-small/Vcdawg_top}; T=$(mktemp -d); R=$(cd .. && pwd)
A="rv64imac_zicsr_zba_zbb_zbc_zbs"; CC="riscv64-unknown-elf-gcc -mcmodel=medany -nostdlib -ffreestanding -Wl,-N,--no-warn-rwx-segments -T bench/link.ld"
WALLY=$R make -s -C ../benchmarks/coremark XLEN=64 ARCH=$A ABI=lp64 ITERATIONS=2 > "$T/cm.log" 2>&1 && cp "../benchmarks/coremark/build/rv64gc-$A/coremark.elf" "$T/coremark.elf" || { echo "CoreMark does not build:"; tail -3 "$T/cm.log"; exit 1; }
for k in 0:sort 1:tree_search 2:interpreter 3:sieve 4:matrix 5:string_scan; do
  $CC -O2 -DK=${k%:*} -march=rv64gc_zba_zbb_zicsr -mabi=lp64d -fno-tree-loop-distribute-patterns -o "$T/${k#*:}.elf" bench/kernels.c || exit 1; done
for k in 0:mem_triad 1:mem_stride 2:mem_random 3:mem_chain 4:mem_pages; do
  $CC -O2 -DK=${k%:*} -march=rv64imac_zicsr_zba_zbb_zbs -mabi=lp64 -o "$T/${k#*:}.elf" bench/mem.c || exit 1; done
for k in 1:ai_fp16 9:ai_fp32_blocked 3:ai_decode; do
  $CC -O3 -ffast-math -DK=${k%:*} -march=rv64gcv_zba_zbb_zfh_zvfh_zicsr -mrvv-max-lmul=m4 -mabi=lp64d -fno-tree-loop-distribute-patterns -o "$T/${k#*:}.elf" bench/ai.c -lgcc || exit 1; done
one() { "$2" "$1" > "$1.$3" 2>&1; }; export -f one
for e in "$T"/*.elf; do echo "$e $B big"; echo "$e $S small"; done | xargs -P "${JOBS:-8}" -L 1 bash -c 'one $0 $1 $2'
# whole-program cycles and instructions, from the simulator
for e in "$T"/*.elf; do for t in big small; do
  awk -v n="$(basename "$e" .elf)" -v t=$t '/^PASS/{for (i = 1; i <= NF; i++) {if ($i ~ /^cycles=/) c = substr($i, 8); if ($i ~ /^inst=/) m = substr($i, 6)}} END{printf "%-16s %-5s cycles=%s instructions=%s\n", n, t, c ? c : "FAILED", m ? m : "-"}' "$e.$t"
done; done > "$T/now"
grep FAILED "$T/now" && exit 1
[ "$UPDATE" = 1 ] && { cp "$T/now" docs/baseline_cycles.txt; echo "cycles: baseline written"; exit 0; }
diff docs/baseline_cycles.txt "$T/now" && echo "cycles: same as the baseline ($(wc -l < "$T/now" | tr -d ' ') runs)" || { echo "cycles: differ from docs/baseline_cycles.txt"; exit 1; }
