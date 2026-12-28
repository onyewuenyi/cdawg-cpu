#!/bin/bash
# The full check, 20 to 50 minutes with 11 processes (52 on a busy machine): every architecture test on the big core, selected suites on
# the mid-size and the small one; random programs, with and without random interrupts, and the directed tests on all three; four small
# cores together, two big and two small ones, one big, one mid-size and two small ones, all three with and without random interrupts; and
# the cycle counts.  usage: [SEED=n] [BIG=sim] [SMALL=sim] [MID=sim] [QUAD=sim] [MIXED=sim] [THREE=sim] run_regress.sh
# Use a new SEED to test new random programs.  BIG and SMALL name other simulators, such as build-gated/Vcdawg_top.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
s=${SEED:-1}; T=$(mktemp -d)
# copies, so that a rebuild during the run cannot change what is being tested
cp "${BIG:-build/Vcdawg_top}" "$T/big" && cp "${SMALL:-build-small/Vcdawg_top}" "$T/small" && cp "${QUAD:-build-small-quad/Vcdawg_top}" "$T/quad" && cp "${MIXED:-build-mixed-quad/Vcdawg_top}" "$T/mixed" && cp "${MID:-build-mid/Vcdawg_top}" "$T/mid" && cp "${THREE:-build-three-quad/Vcdawg_top}" "$T/three" || exit 1
part() { local n=$1; shift; "$@" > "$T/$n.txt" 2>&1; echo $? > "$T/$n.rc"; echo "[$([ "$(cat "$T/$n.rc")" = 0 ] && echo pass || echo FAIL)] $n: $(tail -1 "$T/$n.txt")"; }
SIM=$T/big JOBS=5 part arch-big ./run_tests.sh &
SIM=$T/small JOBS=2 part arch-small ./run_tests.sh I M F D V Zvfh Zvfhmin Zba Zbb Zbs Zaamo Zalrsc H S Sm Interrupts &
SIM=$T/mid JOBS=2 part arch-mid ./run_tests.sh I M F D V Zvfh Zvfhmin Zba Zbb Zbs Zaamo Zalrsc H S Sm Interrupts &
{ export JOBS=2
  SIM=$T/big part random-big ./run_random.sh $((s)) 60 60; SIM=$T/small part random-small ./run_random.sh $((s + 100)) 30 60
  SIM=$T/mid part random-mid ./run_random.sh $((s + 500)) 30 60
  SIM=$T/big GEN=vflow part vflow-big ./run_vrandom.sh $((s + 200)) 60 60; SIM=$T/small GEN=vflow part vflow-small ./run_vrandom.sh $((s + 300)) 40 60
  SIM=$T/mid GEN=vflow part vflow-mid ./run_vrandom.sh $((s + 600)) 40 60
  SIM=$T/big part vrand-big ./run_vrandom.sh $((s + 400)) 20 60
  SIM=$T/big part irq-big ./run_irq.sh "$s" 60; SIM=$T/small SET= part irq-small ./run_irq.sh $((s + 100)) 30; SIM=$T/mid SET= part irq-mid ./run_irq.sh $((s + 500)) 30
  part vdot-big ./run_vdot.sh "$T/big"; part vdot-small ./run_vdot.sh "$T/small"; part vdot-mid ./run_vdot.sh "$T/mid"
  part directed-big ./run_directed.sh "$T/big"; part directed-small ./run_directed.sh "$T/small"; part directed-mid ./run_directed.sh "$T/mid"
  SIM=$T/quad part four-cores ./run_mp.sh "$s" 10; SIM=$T/mixed part big-and-small ./run_mp.sh "$s" 10; SIM=$T/three part three-sizes ./run_mp.sh "$s" 10
  for q in quad mixed three; do SIM=$T/$q IRQ=1 N=10 part irq-$q ./run_mp.sh "$s" 4; done
  part cycles ./run_cycles.sh "$T/big" "$T/small" "$T/mid"; } &
wait
# the suites and their sizes must be those of the baseline: a missing test is a failure too
grep ' pass ' "$T/arch-big.txt" | grep -v ^total > "$T/suites"
diff docs/baseline_suites.txt "$T/suites" || { echo "[FAIL] suites differ from docs/baseline_suites.txt"; echo 1 > "$T/suites.rc"; }
grep -h '^FAIL\|^BAD' "$T"/*.txt | head -20
if [ "$(cat "$T"/*.rc | sort -u)" = 0 ]; then echo "regress: pass (seed $s)"; else echo "regress: FAIL (seed $s, output in $T)"; exit 1; fi
