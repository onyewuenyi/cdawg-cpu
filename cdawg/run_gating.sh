#!/bin/bash
# Compare the core with and without clock gating, on the programs of run_cycles.sh; of Embench only those with floating point, as the
# gated registers are all in the floating-point and vector pipes.  usage: run_gating.sh     (make gating builds what it needs)
#   1. every retired instruction, its result and its cycle must be the same with gating off, on, and on with latch-based clock gates
#   2. the check builds must agree as well: they have assertions on and, without latches, random data in idle registers
#   3. for the gated registers, the share of cycles in which they need a clock.  A proxy for clock power, not a power figure
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
T=$(mktemp -d); EMBENCH="minver nbody st" bench/build_set.sh "$T" || exit 1
V="build build-gated build-gated-asic-check build-gated-check build-small build-small-gated build-small-gated-asic-check build-small-gated-check"
# the trace goes to stderr; only its checksum is kept
one() { { "$2/Vcdawg_top" +trace=100000000 "$1" 2>&1 >&3 | cksum > "$1.$2.sum"; } 3> "$1.$2.out"; }; export -f one
for e in "$T"/*.elf; do for v in $V; do echo "$e $v"; done; done | xargs -P "${JOBS:-9}" -L 1 bash -c 'one $0 $1'
rc=0 n=0
for e in "$T"/*.elf; do for v in $V; do
  case $v in build-small*) b=build-small;; *) b=build;; esac
  if ! grep -q ^PASS "$e.$v.out"; then echo "FAIL $(basename "$e" .elf) on $v"; grep -m3 -i 'fail\|assert' "$e.$v.out"; rc=1
  elif [ "$(cut -d' ' -f2 "$e.$v.sum")" -lt 100000 ]; then echo "FAIL $(basename "$e" .elf) on $v: no trace"; rc=1
  elif ! cmp -s "$e.$b.sum" "$e.$v.sum"; then echo "FAIL $(basename "$e" .elf): the trace on $v differs from that on $b"; rc=1
  elif [ $v != $b ]; then n=$((n + 1)); fi
done; done
echo "traces: $n gated runs identical to the ungated ones"
for v in build-gated-check build-small-gated-check; do
  echo "-- $v: share of cycles in which the gated registers need a clock, by program"
  for e in "$T"/*.elf; do awk -v p="$(basename "$e" .elf)" '
    /^gate /{g = $2 ~ /\.fps/ ? 1 : $2 ~ /\.vps.*\.ln\[/ ? 2 : $2 ~ /\.vps/ ? 3 : $2 ~ /\.vfr/ ? 4 : 5; f[g] += $3; a[g] += $3 * $4 / $5; f[0] += $3; a[0] += $3 * $4 / $5}
    END{if (a[0] == 0) {printf "%-16s no floating point: 0%%\n", p; exit} split("scalar_pipes vector_fp_lanes vector_pipe_data vector_sums serial_vector", N, " "); printf "%-16s all %6.2f%% of %d registers ", p, 100 * a[0] / f[0], f[0]
        for (g = 1; g <= 5; g++) printf "| %s %6.2f%% of %d ", N[g], 100 * a[g] / f[g], f[g]; print ""}' "$e.$v.out"; done
done
[ $rc = 0 ] && echo "gating: pass" || echo "gating: FAIL"
exit $rc
