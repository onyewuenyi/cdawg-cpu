#!/bin/bash
# Run the architecture tests listed on standard input, except those that this same simulator has already passed.  run_tests.sh and
# run_smoke.sh use it.   usage: [SIM=sim] [JOBS=n] [RERUN=1] run_elfs.sh < list > log
# A test is skipped only when the simulator, the test and this script are all byte for byte what they were when it passed.  Failures are
# never remembered.  RERUN=1 runs everything.  The record is .passed/<simulator>/, one line per test; deleting it is always safe.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
SIM=${SIM:-build/Vcdawg_top}; T=$(mktemp -d); cat > "$T/list"
[ -x "$SIM" ] || { echo "no simulator $SIM" >&2; exit 1; }
D=.passed/$(cat "$SIM" run_elfs.sh | shasum -a 256 | cut -c1-32); mkdir -p "$D"
find .passed -type f -mtime +30 -delete; find .passed -mindepth 1 -type d -empty ! -path "$D" -delete        # simulators long gone
xargs -P 4 -n 100 bash -c 'shasum -a 256 "$@" > "$0/sums.$$"' "$T" < "$T/list" || exit 1      # a file each, so that lines stay whole
cat "$T"/sums.* > "$T/sums"
[ -n "$RERUN" ] || cat "$D"/* > "$T/known" 2>/dev/null; touch "$T/known"
awk -v run="$T/run" 'FILENAME == ARGV[1] {ok[$1] = 1; next} $1 in ok {print "PASS " $2 " (earlier run)"; next} {print $2 > run}' "$T/known" "$T/sums"
[ -s "$T/run" ] || exit 0
sort "$T/run" | xargs -P "${JOBS:-8}" -n 4 "$SIM" +max=3000000 > "$T/log" 2>&1; cat "$T/log"
awk 'FILENAME == ARGV[1] {if ($1 == "PASS") ok[$2] = 1; next} $2 in ok {print $1}' "$T/log" "$T/sums" > "$T/new"
[ -s "$T/new" ] && cp "$T/new" "$D/$(basename "$T")"
exit 0
