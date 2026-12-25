#!/bin/bash
# The dot-product test.  usage: run_vdot.sh [simulator]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
E=$(mktemp -d)/vdot.elf
riscv64-unknown-elf-gcc -O1 -march=rv64gcv_zicsr -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-vectorize -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$E" tb/vdot.c && "${1:-build/Vcdawg_top}" "$E"
