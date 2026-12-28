# Build the CDAWG core simulator:  source ../cdawg-env.sh && make
# TIER=small builds the 4-wide version into build-small, TIER=mid the 6-wide one into build-mid
# GATING=1 switches on clock gating and operand isolation; ASIC=1 as well builds the gates as latch and AND instead of clock enables
# CHECK=1 adds assertions, consistency checks of the register free list and of the reorder buffer, random data in idle gated registers, and gating counts
# each combination has a folder of its own, such as build-small-gated-check
# CORES=4 builds four cores that share a larger L2, into build-quad
# TIER=mixed builds two big and two small cores with that L2, into build-mixed-quad
# TIER=three builds one big, one mid-size and two small cores with it, into build-three-quad
# THREADS=4 makes one simulation use four threads, into build-quad-t4 and so on: for long runs of several cores, such as Linux
# lint, smoke, irq (random interrupts), mp (four small cores, then two sizes, then three), regress, cycles: checks (see CLAUDE.md)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
ROOT := $(abspath ..)
SHELL := /bin/bash
# the tools of cdawg-env.sh, so that "make -C cdawg ..." works in a shell that has not sourced it
ifneq ($(wildcard $(ROOT)/.toolchain/bin),)
export WALLY := $(ROOT)
export RISCV := $(ROOT)/.toolchain
export PATH  := $(ROOT)/.toolchain/bin:$(ROOT)/bin:$(PATH)
endif
all:
# packages first; every other file under rtl is found by itself
PKGS := rtl/common/ooo_pkg.sv rtl/common/vpipe_pkg.sv
RTL  := $(ROOT)/src/cvw.sv $(ROOT)/src/ifu/decompress.sv $(ROOT)/src/generic/mux.sv $(PKGS) \
        $(sort $(filter-out $(PKGS),$(wildcard rtl/common/*.sv)) $(wildcard rtl/fe/*.sv rtl/ooo/*.sv rtl/ex/*/*.sv rtl/mem/*.sv rtl/l2/*.sv)) rtl/cdawg_top.sv
# Wally modules the floating-point pipes use, found by name
LIBS := -y $(ROOT)/src/ieu/aes $(addprefix -y $(ROOT)/src/,fpu fpu/fma fpu/postproc fpu/fdivsqrt generic generic/flop)
SF   := $(ROOT)/addins/berkeley-softfloat-3
SFB  := $(abspath build)/softfloat
ifneq ($(filter mixed three,$(TIER)),)
override CORES := 4
endif
B    := build$(if $(filter small mid mixed three,$(TIER)),-$(TIER))$(if $(filter 4,$(CORES)),-quad)$(if $(GATING),-gated)$(if $(ASIC),-asic)$(if $(CHECK),-check)$(if $(THREADS),-t$(THREADS))
TDEF := $(if $(filter small,$(TIER)),+define+CDAWG_SMALL -CFLAGS -DDW=4,$(if $(filter mid,$(TIER)),+define+CDAWG_MID -CFLAGS -DDW=6,-CFLAGS -DDW=8))$(if $(filter mixed three,$(TIER)), +define+CDAWG_MIXED)$(if $(filter three,$(TIER)), +define+CDAWG_THREE)$(if $(filter 4,$(CORES)), +define+CDAWG_QUAD -CFLAGS -DNC=4)$(if $(GATING), +define+CDAWG_GATING)$(if $(ASIC), +define+CDAWG_ASIC) $(if $(CHECK),+define+CDAWG_CHECK --assert,--noassert)$(if $(THREADS), --threads $(THREADS))
# the small and mid-size cores of a build of several sizes are copies of the RTL with other names and sizes
CORE := $(filter rtl/%,$(filter-out rtl/l2/% rtl/cdawg_top.sv,$(RTL)))
COPY := $(if $(filter mixed three,$(TIER)),$(addprefix $(B)/copy/,$(CORE)))$(if $(filter three,$(TIER)), $(addprefix $(B)/copy-mid/,$(CORE)))
FILES = $(filter-out rtl/cdawg_top.sv,$(RTL)) $(COPY) rtl/cdawg_top.sv
# what lint and the build have in common
DESIGN := -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-LATCH -Werror-USERFATAL -Irtl/fe -I$(ROOT)/config/shared -I$(ROOT)/config/rv64gc --top-module cdawg_top $(LIBS)
VFLAGS := --cc --exe --build -j $(or $(BJ),10) -O3 --x-assign fast --x-initial fast -Wno-fatal $(DESIGN) -CFLAGS "-O2 -std=c++17 -Wno-format -I$(SF)/source/include" -LDFLAGS $(SFB)/softfloat.a
all: $(B)/Vcdawg_top
$(B)/Vcdawg_top: $(RTL) rtl/fe/vfields.svh tb/main.cpp tb/iss.h tb/smp.h tb/fpmodel.h tb/trap.h tb/irqgen.h Makefile make_small_copy.py $(SFB)/softfloat.a $(wildcard $(ROOT)/src/fpu/*.sv $(ROOT)/src/fpu/*/*.sv)
	$(if $(COPY),./make_small_copy.py $(B)/copy $(CORE))
	$(if $(filter three,$(TIER)),./make_small_copy.py --mid $(B)/copy-mid $(CORE))
	verilator $(VFLAGS) $(TDEF) --Mdir $(B) $(FILES) tb/main.cpp
# SoftFloat is built here rather than in the submodule, to leave that clean
$(SFB)/softfloat.a:
	@test -f $(SF)/source/include/softfloat.h || { echo "run: git submodule update --init addins/berkeley-softfloat-3"; exit 1; }
	mkdir -p $(SFB) && cp $(SF)/build/Linux-x86_64-GCC/platform.h $(SFB)
	$(MAKE) -C $(SFB) -f $(SF)/build/Linux-x86_64-GCC/Makefile SOURCE_DIR=$(SF)/source SPECIALIZE_TYPE=RISCV softfloat.a > $(SFB)/log 2>&1
small:
	$(MAKE) TIER=small
mid:
	$(MAKE) TIER=mid
quad:
	$(MAKE) TIER=small CORES=4
mixed:
	$(MAKE) TIER=mixed
three:
	$(MAKE) TIER=three
lint:
	./run_lint.sh
# four cores
mp: quad mixed three
	./run_mp.sh
	SIM=build-mixed-quad/Vcdawg_top ./run_mp.sh
	SIM=build-three-quad/Vcdawg_top ./run_mp.sh
# interrupts at random moments: the three cores, then four small ones
irq: all small mid quad
	./run_irq.sh
	SIM=build-small/Vcdawg_top ./run_irq.sh
	SIM=build-mid/Vcdawg_top ./run_irq.sh
	IRQ=1 N=15 ./run_mp.sh
smoke: all
	./run_smoke.sh
regress: lint all small mid quad mixed three
	./run_regress.sh
cycles: all small mid
	./run_cycles.sh
# clock gating against no gating
gating: all small
	$(MAKE) GATING=1
	$(MAKE) GATING=1 TIER=small
	$(MAKE) GATING=1 ASIC=1 CHECK=1
	$(MAKE) GATING=1 ASIC=1 CHECK=1 TIER=small
	$(MAKE) GATING=1 CHECK=1
	$(MAKE) GATING=1 TIER=small CHECK=1
	./run_gating.sh
print-core:
	@echo $(CORE)
print-lint:
	@echo $(DESIGN) $(FILES)
clean:
	rm -rf build build-small build-quad build-quad-t4 build-small-quad-t4 build-small-quad build-quad-check build-small-quad-check build-mixed-quad build-mixed-quad-t4 build-mixed-quad-check build-gated build-gated-asic-check build-gated-check build-small-gated build-small-gated-asic-check build-small-gated-check build-mid build-three-quad
.PHONY: all small mid quad mixed three mp irq lint smoke regress cycles gating print-core print-lint clean
