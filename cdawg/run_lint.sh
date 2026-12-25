#!/bin/bash
# Lint the three cores with Verilator, the big one with clock gating too, four of the big and of the small, and the builds of two and of three sizes.  usage: run_lint.sh [changed file]
# Prints FILE:LINE for every warning that is not in docs/lint_known.txt and fails if there is one.  With a file, its own come first.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
make -s print-lint > "$T/args" && make -s print-lint TIER=mixed B="$T" > "$T/args-mixed" && make -s print-lint TIER=three B="$T" > "$T/args-three" || exit 1
./make_small_copy.py "$T/copy" $(make -s print-core) && ./make_small_copy.py --mid "$T/copy-mid" $(make -s print-core) || exit 1
i=0
for t in "" "+define+CDAWG_SMALL" "+define+CDAWG_MID" "+define+CDAWG_GATING +define+CDAWG_ASIC" "+define+CDAWG_GATING +define+CDAWG_CHECK" \
  "+define+CDAWG_QUAD +define+CDAWG_CHECK" "+define+CDAWG_QUAD +define+CDAWG_SMALL" "+define+CDAWG_QUAD +define+CDAWG_MIXED +define+CDAWG_CHECK" \
  "+define+CDAWG_QUAD +define+CDAWG_MIXED +define+CDAWG_THREE"; do i=$((i + 1))
  case $t in *THREE*) a=args-three;; *MIXED*) a=args-mixed;; *) a=args;; esac
  xargs verilator --lint-only -Wno-fatal $t < "$T/$a" > "$T/log$i" 2>&1 || echo "%Error: verilator failed ($t)" >> "$T/log$i" &
done; wait
# one line per message, the same for a copy of a file as for the file, the same for each of several cores, without line numbers or the build machine's paths, so that unrelated edits do not make an old warning look new
W="$(cd .. && pwd)/"
cat "$T"/log* | grep '^%\(Warning\|Error\)' | sed "s|$T/copy-mid/||g; s|$T/copy/||g; s|$W||g; s|^\(%[A-Za-z]*[-A-Z]*: \)rtl/|\1cdawg/rtl/|; s|cdawg_top\.[gsm]\[[0-9]\]|cdawg_top.g[0]|g" | sort -u > "$T/all"
while IFS= read -r l; do
  k=$(sed -E 's/:[0-9]+:[0-9]+:/:/' <<< "$l")
  grep -qxF -- "$k" docs/lint_known.txt || echo "$l"
done < "$T/all" > "$T/new"
if [ -n "$1" ]; then f=$(basename "$1"); { grep -F "/$f:" "$T/new"; grep -vF "/$f:" "$T/new"; } > "$T/o"; mv "$T/o" "$T/new"; fi
[ "$SHOW" = 1 ] && sed -E 's/:[0-9]+:[0-9]+:/:/' "$T/all" | sort -u
if [ -s "$T/new" ]; then cat "$T/new"; echo "lint: $(wc -l < "$T/new" | tr -d ' ') new messages"; exit 1; fi
echo "lint: clean, all cores ($(wc -l < "$T/all" | tr -d ' ') known warnings)"
