#!/bin/bash
# Build the programs that run_cycles.sh and run_gating.sh use.  usage: build_set.sh folder
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
T=$1; cd "$(dirname "$0")/.." || exit 1
R=$(cd .. && pwd)
A="rv64imac_zicsr_zba_zbb_zbc_zbs"; CC="riscv64-unknown-elf-gcc -mcmodel=medany -nostdlib -ffreestanding -Wl,-N,--no-warn-rwx-segments -T bench/link.ld"
WALLY=$R make -s -C ../benchmarks/coremark XLEN=64 ARCH=$A ABI=lp64 ITERATIONS=2 > "$T/cm.log" 2>&1 && cp "../benchmarks/coremark/build/rv64gc-$A/coremark.elf" "$T/coremark.elf" || { echo "CoreMark does not build:"; tail -3 "$T/cm.log"; exit 1; }
for k in 0:sort 1:tree_search 2:interpreter 3:sieve 4:matrix 5:string_scan 6:int_chains; do
  $CC -O2 -DK=${k%:*} -march=rv64gc_zba_zbb_zicsr -mabi=lp64d -fno-tree-loop-distribute-patterns -o "$T/${k#*:}.elf" bench/kernels.c || exit 1; done
for k in 0:mem_triad 1:mem_stride 2:mem_random 3:mem_chain 4:mem_pages; do
  $CC -O2 -DK=${k%:*} -march=rv64imac_zicsr_zba_zbb_zbs -mabi=lp64 -o "$T/${k#*:}.elf" bench/mem.c || exit 1; done
for k in 1:ai_fp16 9:ai_fp32_blocked 3:ai_decode; do
  $CC -O3 -ffast-math -DK=${k%:*} -march=rv64gcv_zba_zbb_zfh_zvfh_zicsr -mrvv-max-lmul=m4 -mabi=lp64d -fno-tree-loop-distribute-patterns -o "$T/${k#*:}.elf" bench/ai.c -lgcc || exit 1; done
