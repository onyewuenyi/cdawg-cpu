#!/bin/bash
# AI-style kernels as scalar code, vector code, and vector code in groups of up to four registers (vector x4), with what limits each.  usage: bench/run_ai.sh [simulator] [memory latency]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")/.." || exit 1
SIM=${1:-build/Vcdawg_top}; L=${2:-100}; T=${KEEP:-$(mktemp -d)}; rc=0; mkdir -p "$T"
one() {
  local A=rv64gc_zba_zbb_zfh_zicsr; [ "$2" = v ] && A=rv64gcv_zba_zbb_zfh_zvfh_zicsr
  local G=; [ "$2" = g ] && { A=rv64gcv_zba_zbb_zfh_zvfh_zicsr; G=-mrvv-max-lmul=m4; }
  [ "$2" = d ] && { A=rv64gcv_zba_zbb_zfh_zvfh_zicsr; G=-DDOT; }
  riscv64-unknown-elf-gcc -O3 -ffast-math -DK="$1" -march=$A $G -mabi=lp64d -mcmodel=medany -nostdlib -ffreestanding -fno-tree-loop-distribute-patterns \
    -Wl,-N,--no-warn-rwx-segments -T bench/link.ld -o "$T/$1$2.elf" bench/ai.c -lgcc && "$SIM" +stats +lat="$L" "$T/$1$2.elf" > "$T/$1$2.txt" 2>&1
}
export -f one; export SIM L T
want() { case $1$2 in *s) ;; 9g|7?|8?) return 1;; 0d|2d) ;; *d) return 1;; esac; }          # d: with the dot-product instruction
for k in 0 1 2 3 4 5 6 7 8 9; do for m in s v g d; do want $k $m && echo "$k $m"; done; done | xargs -P "${JOBS:-9}" -L 1 bash -c 'one $0 $1'
printf '%-35s %-9s %9s %6s  %s\n' kernel code cycles ipc "limited by"
for k in 0 1 2 3 4 5 6 7 8 9; do
  for m in s v g d; do f="$T/$k$m.txt"; want $k $m || continue; grep -q ^PASS "$f" || { echo "kernel $k$m: $(grep -m1 FAIL "$f")"; rc=1; continue; }
    [ "$(grep '^check' "$T/${k}s.txt")" = "$(grep '^check' "$f")" ] || { echo "kernel $k$m: result differs from scalar code"; rc=1; }
    awk -v m=$m '/ cycles .* instructions/{c=$(NF-3); i=$(NF-1); n=$0; sub(/: .*/,"",n)} /^  limited by/{sub(/^  limited by +/,""); l=$0} END{printf "%-35s %-9s %9d %6.2f  %s\n", n, (m=="s" ? "scalar" : m=="v" ? "vector" : m=="g" ? "vector x4" : "dot4"), c, i/c, l}' "$f"; done
done
exit $rc
