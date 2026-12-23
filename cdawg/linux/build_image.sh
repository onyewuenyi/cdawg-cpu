#!/bin/bash
# Build fw_jump.bin and Image (Linux with a BusyBox shell inside it) for run_linux.sh, in a Docker container.
#   build_image.sh [folder]      default folder: linux/image.  Downloads the sources (checked against the sums below) and Debian's
#                                RISC-V cross compiler; the work stays in the Docker volume cdawg-linux, so a second run is quick
#                                remove it all with: docker volume rm cdawg-linux; docker image rm cdawg-linux-tools
# usage: [CPUS=4] build_image.sh [folder]
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
set -eo pipefail
CPUS=${CPUS:-4}
if [ "$1" != --inside ]; then
  cd "$(dirname "$0")"; OUT=${1:-image}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
  [ -f ../../addins/coremark/coremark.h ] || { echo "run: git submodule update --init addins/coremark"; exit 1; }
  docker build -q -t cdawg-linux-tools - <<'D'
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev gcc-riscv64-linux-gnu libc6-dev-riscv64-cross make \
  flex bison bc curl ca-certificates xz-utils bzip2 python3 perl kmod && rm -rf /var/lib/apt/lists/*
D
  exec docker run --rm --name cdawg-linux-build --cpus "$CPUS" --memory 4g -e CPUS="$CPUS" -v cdawg-linux:/work -v "$PWD":/src:ro -v "$PWD/../../addins/coremark":/coremark:ro -v "$OUT":/out \
    cdawg-linux-tools bash /src/build_image.sh --inside
fi

LINUX=6.18.70 BUSYBOX=1.37.0 OPENSBI=1.8.1
export ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- KBUILD_BUILD_USER=cdawg KBUILD_BUILD_HOST=build
cd /work
get() {                                                         # url sum folder: download, check, unpack once
  [ -d "$3" ] && return
  curl -fsSL --retry 3 -o "$3.tar" "$1"; echo "$2  $3.tar" | sha256sum -c -
  mkdir "$3.part"; tar xf "$3.tar" -C "$3.part" --strip-components=1; mv "$3.part" "$3"; rm "$3.tar"
}
rm -rf ./*.part
get https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$LINUX.tar.xz 92226180b2aebb92a50e71842f84d94d032ac5bbca38adbb9fd975ddeba4c31c linux-$LINUX
get https://busybox.net/downloads/busybox-$BUSYBOX.tar.bz2 3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4 busybox-$BUSYBOX
get https://github.com/riscv-software-src/opensbi/archive/refs/tags/v$OPENSBI.tar.gz fb1ae61a85e966322101acb1c982f84d9eaafc4de7dd474a7d7546d9bb321c6f opensbi-$OPENSBI

echo "== OpenSBI"
make -C opensbi-$OPENSBI -j"$CPUS" PLATFORM=generic FW_JUMP=y FW_PAYLOAD=n FW_DYNAMIC=n > opensbi.log 2>&1 || { tail -30 opensbi.log; exit 1; }
cp opensbi-$OPENSBI/build/platform/generic/firmware/fw_jump.{bin,elf} /out/

echo "== BusyBox"
( cd busybox-$BUSYBOX
  make defconfig > ../busybox.log 2>&1
  sed -i -e 's/.*CONFIG_STATIC is not set/CONFIG_STATIC=y/' -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' -e 's/^\(CONFIG_SHA[0-9]*_HWACCEL\)=y/# \1 is not set/' .config
  { yes '' || true; } | make oldconfig >> ../busybox.log 2>&1
  make -j"$CPUS" busybox >> ../busybox.log 2>&1 ) || { tail -30 busybox.log; exit 1; }

echo "== programs"
CF="-O2 -static -march=rv64gcv_zba_zbb_zbs -mabi=lp64d"
${CROSS_COMPILE}gcc $CF -Wall -o stress /src/stress.c -lpthread
${CROSS_COMPILE}gcc $CF -I/coremark -I/coremark/posix -DPERFORMANCE_RUN=1 "-DFLAGS_STR=\"$CF\"" -o coremark /coremark/core_*.c /coremark/posix/core_portme.c
cat > workload <<'W'
#!/bin/sh
# workload [stress|coremark]: one of them, or both.  CoreMark does 30 iterations: too short a run for an official score,
# and it says so ("Errors detected"), so only its own checks of the results count
[ "$1" = coremark ] || stress || exit 1
[ "$1" = stress ] && exit 0
coremark 0 0 0x66 30 7 1 2000 > /tmp/cm; s=$?; cat /tmp/cm
[ $s = 0 ] && grep -q 'crcfinal' /tmp/cm && ! grep -q 'should be' /tmp/cm
W

echo "== root file system"
printf 'root::0:0:root:/root:/bin/sh\n' > passwd
printf 'root:x:0:\n' > group
printf '::sysinit:/bin/mount -t devtmpfs dev /dev\n::sysinit:/bin/mount -t proc proc /proc\n::sysinit:/bin/mount -t sysfs sysfs /sys\n::sysinit:/bin/hostname cdawg\nttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100\n' > inittab
{ for d in /dev /proc /sys /bin /sbin /etc /root /tmp; do echo "dir $d 0755 0 0"; done
  echo "nod /dev/console 0600 0 0 c 5 1"
  echo "file /bin/busybox /work/busybox-$BUSYBOX/busybox 0755 0 0"
  for p in stress coremark workload; do echo "file /bin/$p /work/$p 0755 0 0"; done
  for f in passwd group inittab; do echo "file /etc/$f /work/$f 0644 0 0"; done
  for c in sh mount hostname login uname cat echo ls ps dmesg free md5sum grep; do echo "slink /bin/$c /bin/busybox 0777 0 0"; done
  for c in init getty poweroff; do echo "slink /sbin/$c /bin/busybox 0777 0 0"; done
  echo "slink /init /bin/busybox 0777 0 0"; } > rootfs.list

echo "== Linux"
cd linux-$LINUX
make KCONFIG_ALLCONFIG=/src/kernel.config allnoconfig > ../linux.log 2>&1 || { tail -30 ../linux.log; exit 1; }
grep '^CONFIG' /src/kernel.config | grep -vxFf .config | sed 's/^/not taken: /' || true
make -j"$CPUS" Image >> ../linux.log 2>&1 || { grep -m5 -B2 -A8 -i error ../linux.log || tail -30 ../linux.log; exit 1; }
cp arch/riscv/boot/Image vmlinux System.map /out/; cp .config /out/config
ls -l /out
