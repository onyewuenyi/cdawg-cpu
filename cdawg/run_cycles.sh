#!/bin/bash
# Cycles and instructions of the benchmarks on the three cores, compared with docs/baseline_cycles.txt.  usage: [UPDATE=1] run_cycles.sh [big] [small] [mid]
# A change that should not affect timing must print no difference.  UPDATE=1 records new numbers, for a change that should.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
B=${1:-build/Vcdawg_top} S=${2:-build-small/Vcdawg_top} M=${3:-build-mid/Vcdawg_top}; T=$(mktemp -d)
bench/build_set.sh "$T" || exit 1
one() { "$2" "$1" > "$1.$3" 2>&1; }; export -f one
L=$(for p in mem_chain primecount; do echo "$T/$p.elf"; done; ls "$T"/*.elf | grep -v 'mem_chain\|primecount')          # the long ones first
for e in $L; do echo "$e $B big"; echo "$e $M mid"; echo "$e $S small"; done | xargs -P "${JOBS:-8}" -L 1 bash -c 'one $0 $1 $2'
# whole-program cycles and instructions, from the simulator
for e in "$T"/*.elf; do for t in big mid small; do
  awk -v n="$(basename "$e" .elf)" -v t=$t '/^PASS/{for (i = 1; i <= NF; i++) {if ($i ~ /^cycles=/) c = substr($i, 8); if ($i ~ /^inst=/) m = substr($i, 6)}} END{printf "%-16s %-5s cycles=%s instructions=%s\n", n, t, c ? c : "FAILED", m ? m : "-"}' "$e.$t"
done; done > "$T/now"
grep FAILED "$T/now" && exit 1
[ "$UPDATE" = 1 ] && { cp "$T/now" docs/baseline_cycles.txt; echo "cycles: baseline written"; exit 0; }
diff docs/baseline_cycles.txt "$T/now" && echo "cycles: same as the baseline ($(wc -l < "$T/now" | tr -d ' ') runs)" || { echo "cycles: differ from docs/baseline_cycles.txt"; exit 1; }
