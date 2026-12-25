#!/bin/bash
# Lock-step random testing.  usage: run_random.sh [first-seed] [count] [memory latency]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
F=${1:-1} N=${2:-200} L=${3:-100}; D=$(mktemp -d)
export D
seq "$F" $((F + N - 1)) | xargs -P ${JOBS:-8} -I{} sh -c 'python3 tb/randgen.py {} > $D/r{}.S && riscv64-unknown-elf-gcc -march=rv64gc_zba_zbb_zbc_zbs_zicond_zfh_zfa -mabi=lp64 -mcmodel=medany -nostdlib -Wl,-N,--no-warn-rwx-segments -Ttext=0x80000000 -o $D/r{}.elf $D/r{}.S' 
find "$D" -name '*.elf' | xargs -P ${JOBS:-8} -n 8 ${SIM:-build/Vcdawg_top} +lat="$L" +max=5000000 > "$D/log" 2>&1
grep -A2 ^FAIL "$D/log" | head -30
P=$(grep -c ^PASS "$D/log")
echo "random: $P of $N pass, $(awk '/^PASS/{split($4,a,"=");n+=a[2]}END{print n+0}' "$D/log") instructions checked (seeds $F.., latency $L, $D)"
[ "$P" -eq "$N" ]
