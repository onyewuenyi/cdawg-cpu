#!/bin/bash
# After an edit to RTL that CDAWG compiles, lint both cores.  New messages go back to Claude (exit 2); anything else is silent.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
f=$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("tool_input", {}).get("file_path", ""))')
R=$(cd "$(dirname "$0")/../.." && pwd)
case "$f" in
  "$R"/cdawg/rtl/*.sv | "$R"/cdawg/rtl/*.svh) ;;
  "$R"/src/fpu/*.sv | "$R"/src/generic/*.sv | "$R"/src/ieu/aes/*.sv | "$R"/src/cvw.sv | "$R"/src/ifu/decompress.sv) ;;   # Wally files CDAWG uses
  *) exit 0 ;;
esac
[ -d "$R/.toolchain/bin" ] && PATH="$R/.toolchain/bin:$PATH"
command -v verilator > /dev/null || { echo "lint-rtl: verilator not found, not linted" >&2; exit 1; }
out=$("$R/cdawg/run_lint.sh" "$f" 2>&1) && exit 0
echo "$out" | head -30 >&2
exit 2
