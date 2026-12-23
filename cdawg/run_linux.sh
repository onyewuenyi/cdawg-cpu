#!/bin/bash
# Boot firmware and Linux on the core in simulation.
#   run_linux.sh test            the boot path only, with a small firmware in place of Linux: a few seconds, needs no image
#   run_linux.sh folder [text]   boot fw_jump.bin and Image from the folder until the console prints the text (default: log in as root,
#                                run a command).  build_image.sh makes them in linux/image.  Takes 5 to 8 minutes
#   CMD=workload run_linux.sh folder   run this command instead (workload: linux/stress.c and CoreMark); fails if the command does
#   with four cores: SIM=build-small-quad/Vcdawg_top (the folder name says how many, and
#   -mixed that two are big and two small)
# usage: [SIM=sim] [CMD=command] [OPTS="+max=N +nocheck +trace=N +from=cycle"] run_linux.sh test|folder [text]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
cd "$(dirname "$0")" || exit 1
[ -d ../.toolchain/bin ] && PATH="$PWD/../.toolchain/bin:$PATH"          # the tools, if cdawg-env.sh was not sourced
SIM=${SIM:-build/Vcdawg_top}; T=$(mktemp -d); DT=0x87e00000
case $SIM in *-mixed*) NC='4 -DMIXED';; *-quad*) NC=4;; *) NC=1;; esac
riscv64-unknown-elf-gcc -E -P -x assembler-with-cpp -DNC=$NC linux/cdawg.dts | dtc -q -I dts -O dtb -o "$T/cdawg.dtb" - || exit 1
if [ "$1" = test ]; then
  riscv64-unknown-elf-gcc -O2 -march=rv64imac_zicsr_zifencei -mabi=lp64 -mcmodel=medany -nostdlib -ffreestanding -Wl,-N,--no-warn-rwx-segments \
    -Wl,--defsym=stack_top=0x80100000,--section-start=boot=0x80000000,-Ttext=0x80001000 -o "$T/t.elf" linux/boot_test.c || exit 1
  riscv64-unknown-elf-objcopy -O binary "$T/t.elf" "$T/t.bin"
  exec "$SIM" +max=3000000 $OPTS +load="$T/t.bin"@0x80000000 +load="$T/cdawg.dtb"@$DT +boot=0x80000000 +dtb=$DT +harts=1 "+input=login: |root\n" "+until=root
boot test passed"
fi
[ -f "$1/fw_jump.bin" ] && [ -f "$1/Image" ] || { echo "no fw_jump.bin and Image in '$1'"; exit 1; }
[ "$(wc -c < "$1/Image")" -lt $((0x2000000)) ] || { echo "Image is over 32 MiB: OpenSBI puts the device tree at 0x82200000, inside it"; exit 1; }
A=("$SIM" $OPTS +load="$1/fw_jump.bin"@0x80000000 +load="$1/Image"@0x80200000 +load="$T/cdawg.dtb"@$DT +boot=0x80000000 +dtb=$DT)
if [ -n "$2" ]; then exec "${A[@]}" "+until=$2"; fi
"${A[@]}" "+input=login:|root\n" "+input=# |${CMD:-uname -a; cat /proc/cpuinfo}; echo status \$? boot \$((40 + 2)) done\n" "+until=boot 42 done" | tee "$T/log"
[ "${PIPESTATUS[0]}" = 0 ] && grep -q '^status 0 boot 42 done' "$T/log"
