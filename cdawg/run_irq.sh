#!/bin/bash
# Interrupts at random moments, for programs that know nothing of them: random programs, vector programs, whose results must be those of
# Sail, and benchmarks, which check their own and run in all modes: M, S, U, and as a guest.  The harness makes the interrupts
# (tb/irqgen.h) and starts each program through the handlers in tb/irq_handler.S, which leave no trace.  The model checks every
# instruction, and besides that an interrupt that is due is taken, and soon; that no other is; that the core goes on where it was; and
# that a device sees each access once.  "again" in the output is the command that repeats a failure: add +trace=N +from=cycle.
# usage: [SIM=sim] [SET="name..."] run_irq.sh [first seed] [count]
# count: random programs, and a third as many of each kind of vector programs.  SET: benchmarks of bench/build_set.sh, or nothing
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
SET=${SET-coremark interpreter sort string_scan matrix ai_fp16 ai_fp32_blocked crc32 edn huffbench matmult-int nsichneu slre statemate ud wikisort}
export BARE="-nostdlib -Wl,-N,--no-warn-rwx-segments"
handler() { riscv64-unknown-elf-gcc -march=rv64gcv_zicsr_zifencei -mabi=lp64d $BARE -Wl,-Ttext=0x87ff0000 -o "$1" tb/irq_handler.S; }
[ "$1" = handler ] && { handler "$2"; exit; }          # for run_mp.sh
export IRQ=1 SIM=${SIM:-build/Vcdawg_top} T; T=$(mktemp -d); s=${1:-1} n=${2:-24}; handler "$T/handler" || exit 1
[ -x "$SIM" ] || { echo "no simulator $SIM"; exit 1; }
one() {                                       # kind of program or its name, and the seed
  local f=$T/$1-$2 o="+max=5000000 +lat=$((1 + $2 * 37 % 200))" p=$T/$1-$2.elf
  local cc="riscv64-unknown-elf-gcc -mabi=lp64 -mcmodel=medany $BARE -Ttext=0x80000000 -o $f.elf $f.S"
  case $1 in
    random) python3 tb/randgen.py "$2" > "$f.S" && $cc -march=rv64gc_zba_zbb_zbc_zbs_zicond_zfh_zfa;;
    vflow | vrand) python3 tb/$1.py "$2" > "$f.S" && $cc -march=rv64gcv_zvbb_zvfh; o="$o +vund +sig=$f.sig"
      sail_riscv_sim --config act/sail.json --inst-limit 400000 --test-signature="$f.ref" --signature-granularity 8 "$f.elf" > "$f.sail" 2>&1;;
    *) p=$T/$1.elf o="$o +irqmode=$(($2 % 5))";;
  esac
  "$SIM" "+irq=$2@$T/handler" $o "$p" > "$f.out" 2>&1
  if ! grep -q ^PASS "$f.out"; then
    grep -A3 ^FAIL "$f.out" | sed "s/^FAIL [^ ]*/FAIL $1 $2:/" > "$f.bad"; [ -s "$f.bad" ] || echo "FAIL $1 $2: no result" > "$f.bad"
  elif [ -f "$f.sail" ] && ! cmp -s "$f.ref" "$f.sig"; then
    echo "FAIL $1 $2: the results differ from Sail's: $(cmp "$f.ref" "$f.sig" 2>&1 | sed 's/.*differ: //')" > "$f.bad"; fi
  [ ! -f "$f.bad" ] || echo "  again: $SIM +irq=$2@$T/handler $o $p" >> "$f.bad"; }
export -f one
# those of Embench, so that no more of them are built than are needed
E=$(printf '%s\n' $SET | grep -vxE 'coremark|sort|tree_search|interpreter|sieve|matrix|string_scan|int_chains|mem_.*|ai_.*' | xargs)
[ -n "$SET" ] && { EMBENCH=$E bench/build_set.sh "$T" > "$T/build" 2>&1 || touch "$T/unbuilt"; } &
for ((i = s; i < s + n; i++)); do echo "random $i"; [ $((i % 3)) = 0 ] && echo "vflow $i" && echo "vrand $i"; done > "$T/list"
xargs -P "${JOBS:-8}" -L 1 bash -c 'one $0 $1' < "$T/list"; wait
[ -f "$T/unbuilt" ] && { cat "$T/build"; exit 1; }
i=$s; for p in $SET; do echo "$p $i"; i=$((i + 1)); done > "$T/set"
xargs -P "${JOBS:-8}" -L 1 bash -c 'one $0 $1' < "$T/set"
find "$T" -name '*.bad' | sort | head -12 | xargs cat | cut -c1-600
a=$(($(cat "$T/list" "$T/set" | wc -l))) b=$(($(find "$T" -name '*.bad' | wc -l)))
cat "$T"/*.out | awk -v a=$a -v b=$b -v s="$s" '
  /^  interrupts: / {
    n += $2; if ($6 > w) w = $6
    sub(/.*in front of: /, ""); m = split($0, f, ", ")               # such as "load 12, store 3": add up what was interrupted
    for (i = 1; i <= m; i++) {v = f[i]; sub(/.* /, "", v); sub(/ [0-9]*$/, "", f[i]); if (!(f[i] in c)) o[++k] = f[i]; c[f[i]] += v}}
  END {
    if (k) printf "  interrupted in front of:"; for (i = 1; i <= k; i++) printf " %s %d%s", o[i], c[o[i]], (i < k ? "," : "\n")
    printf "random interrupts: %d of %d programs pass, %d interrupts, the longest wait %d cycles (seeds %d..)\n", a - b, a, n, w, s}'
[ $b -eq 0 ]
