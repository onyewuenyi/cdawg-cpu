#!/bin/bash
# Lint both cores with Verilator.  usage: run_lint.sh [changed file]
# Prints FILE:LINE for every warning that is not in docs/lint_known.txt and fails if there is one.  With a file, its own come first.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
make -s print-lint > "$T/args" || exit 1
for t in "" +define+CDAWG_SMALL; do
  xargs verilator --lint-only -Wno-fatal $t < "$T/args" > "$T/log$t" 2>&1 || echo "%Error: verilator failed ($t)" >> "$T/log$t" &
done; wait
# one line per message, without line numbers or the build machine's paths, so that unrelated edits do not make an old warning look new
W="$(cd .. && pwd)/"
cat "$T"/log* | grep '^%\(Warning\|Error\)' | sed "s|$W||g; s|^\(%[A-Za-z]*[-A-Z]*: \)rtl/|\1cdawg/rtl/|" | sort -u > "$T/all"
while IFS= read -r l; do
  k=$(sed -E 's/:[0-9]+:[0-9]+:/:/' <<< "$l")
  grep -qxF -- "$k" docs/lint_known.txt || echo "$l"
done < "$T/all" > "$T/new"
if [ -n "$1" ]; then f=$(basename "$1"); { grep -F "/$f:" "$T/new"; grep -vF "/$f:" "$T/new"; } > "$T/o"; mv "$T/o" "$T/new"; fi
[ "$SHOW" = 1 ] && sed -E 's/:[0-9]+:[0-9]+:/:/' "$T/all" | sort -u
if [ -s "$T/new" ]; then cat "$T/new"; echo "lint: $(wc -l < "$T/new" | tr -d ' ') new messages"; exit 1; fi
echo "lint: clean, both cores ($(wc -l < "$T/all" | tr -d ' ') known warnings)"
