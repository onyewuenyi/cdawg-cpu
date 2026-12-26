#!/bin/bash
# The test of sums that add to themselves, scalar and vector.  usage: run_fpsum.sh [simulator]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
E=$(mktemp -d)/fpsum.elf
riscv64-unknown-elf-gcc -O2 -march=rv64gcv_zfh_zicsr -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-vectorize -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$E" tb/fpsum.c && "${1:-build/Vcdawg_top}" "$E"
