#!/bin/bash
# Run architecture-test suites on the CDAWG core, several processes at a time.
# Tests that this same simulator has already passed are not run again; RERUN=1 runs them all.
# usage: [JOBS=n] [RERUN=1] run_tests.sh [suite ...]     (default: every suite built for the core, unprivileged and privileged)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
E=../addins/riscv-arch-test/work/cdawg/elfs
SUITES=("$@")
[ ${#SUITES[@]} -eq 0 ] && SUITES=($(ls $E/rv64i $E/priv | grep -v ':$'))
OUT=$(mktemp -d)
for s in "${SUITES[@]}"; do find $E/*/$s -name '*.elf' 2>/dev/null; done | sort > "$OUT/list"
./run_elfs.sh < "$OUT/list" > "$OUT/log" 2>&1
for s in "${SUITES[@]}"; do
  printf '%-12s %4d pass %4d fail\n' "$s" "$(grep -c "^PASS.*/$s/" "$OUT/log")" "$(grep -c "^FAIL.*/$s/" "$OUT/log")"
done
echo "total: $(wc -l < "$OUT/list") tests, $(grep -c ^PASS "$OUT/log") pass, $(grep -c ^FAIL "$OUT/log") fail, $(grep -c "^PASS.*(earlier run)" "$OUT/log") skipped: passed earlier   (log: $OUT/log)"
cp "$OUT/log" build/last_tests.log
[ -s "$OUT/list" ] && [ "$(grep -c ^PASS "$OUT/log")" -eq "$(wc -l < "$OUT/list")" ]
