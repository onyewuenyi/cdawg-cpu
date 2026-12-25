#!/bin/bash
# Random vector programs on the core and on Sail; their signatures must match.  usage: run_vrandom.sh [first-seed] [count] [memory latency]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
# GEN=vflow: dense code with loops and branches instead.  VU= TU=1: agnostic filling on, programs that do not depend on it
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
export VU=${VU-+vund}
F=${1:-1} N=${2:-40}; export L=${3:-100} D=$(mktemp -d) SIM=${SIM:-build/Vcdawg_top}
one() {
  python3 tb/${GEN:-vrand}.py $1 > $D/$1.S && riscv64-unknown-elf-gcc -march=rv64gcv_zvbb_zvfh -mabi=lp64 -mcmodel=medany -nostdlib -Wl,-N,--no-warn-rwx-segments \
    -Ttext=0x80000000 -o $D/$1.elf $D/$1.S || { echo "BAD $1: does not build"; return; }
  sail_riscv_sim --config act/sail.json --inst-limit 400000 --test-signature=$D/$1.ref --signature-granularity 8 $D/$1.elf > $D/$1.sail 2>&1
  $SIM $VU +lat=$L +max=5000000 +sig=$D/$1.sig $D/$1.elf > $D/$1.out 2>&1
  if ! grep -q ^PASS $D/$1.out; then echo "BAD $1: $(tail -1 $D/$1.out)"
  elif [ ! -s $D/$1.ref ] || ! cmp -s $D/$1.ref $D/$1.sig; then echo "BAD $1: signatures differ at line $(cmp $D/$1.ref $D/$1.sig | sed 's/.*line //')"
  else echo "OK $1"; fi
}
export -f one
seq "$F" $((F + N - 1)) | xargs -P ${JOBS:-8} -I{} bash -c 'one {}' > "$D/log"
grep BAD "$D/log" | sort -n -k2 | head -20
P=$(grep -c ^OK "$D/log"); echo "random vector: $P of $N match Sail (seeds $F.., latency $L, $D)"
[ "$P" -eq "$N" ]
