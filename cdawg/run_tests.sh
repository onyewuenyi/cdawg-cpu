#!/bin/bash
# Run architecture-test suites on the CDAWG core, several processes at a time.
# usage: run_tests.sh [suite ...]     (default: every suite the core implements)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
E=../addins/riscv-arch-test/work/cdawg/elfs/rv64i
SUITES=("$@")
[ ${#SUITES[@]} -eq 0 ] && SUITES=(I M Zmmul Zaamo Zalrsc Zba Zbb Zbc Zbs Zca Zcb Zicond Zicsr Zicntr Zihpm Zifencei Zihintpause Zihintntl Zbkc Zicclsm F D Zfh Zfhmin Zfa Zcd)
OUT=$(mktemp -d)
for s in "${SUITES[@]}"; do find $E/$s -name '*.elf'; done | sort > "$OUT/list"
xargs -P ${JOBS:-8} -n 4 build/Vcdawg_top +max=3000000 < "$OUT/list" > "$OUT/log" 2>&1
for s in "${SUITES[@]}"; do
  printf '%-12s %4d pass %4d fail\n' "$s" "$(grep -c "^PASS.*/$s/" "$OUT/log")" "$(grep -c "^FAIL.*/$s/" "$OUT/log")"
done
echo "total: $(wc -l < "$OUT/list") tests, $(grep -c ^PASS "$OUT/log") pass, $(grep -c ^FAIL "$OUT/log") fail   (log: $OUT/log)"
cp "$OUT/log" build/last_tests.log
[ -s "$OUT/list" ] && [ "$(grep -c ^PASS "$OUT/log")" -eq "$(wc -l < "$OUT/list")" ]
