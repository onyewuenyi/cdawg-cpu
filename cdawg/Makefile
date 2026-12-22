# Build the CDAWG core simulator:  source ../cdawg-env.sh && make
# TIER=small builds the 3-wide version into build-small
# CHECK=1 adds a consistency check of the register free list
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
ROOT := $(abspath ..)
# in compile order: the package first
RTL  := $(ROOT)/src/cvw.sv $(ROOT)/src/ifu/decompress.sv $(ROOT)/src/generic/mux.sv $(addprefix rtl/, common/ooo_pkg.sv \
        frontend/tage_mp.sv frontend/ittage.sv frontend/frontend.sv decode/decoder.sv memory/mmu.sv core/iq.sv execute/exec_units.sv execute/fpunit.sv \
        core/csr.sv memory/lsu.sv vector/vfest.sv vector/vcrypto.sv decode/vdec.sv vector/vpipe.sv vector/vec.sv memory/l2.sv core/core.sv cdawg_top.sv)
# Wally modules the floating-point pipes use, found by name
LIBS := -y $(ROOT)/src/ieu/aes $(addprefix -y $(ROOT)/src/,fpu fpu/fma fpu/postproc fpu/fdivsqrt generic generic/flop)
SF   := $(ROOT)/addins/berkeley-softfloat-3
SFB  := $(abspath build)/softfloat
B    := $(if $(filter small,$(TIER)),build-small,build)
TDEF := $(if $(filter small,$(TIER)),+define+CDAWG_SMALL -CFLAGS -DDW=3,-CFLAGS -DDW=6)$(if $(CHECK), +define+CDAWG_CHECK)
VFLAGS := --cc --exe --build -j $(or $(BJ),10) -O3 --x-assign fast --x-initial fast --noassert -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-LATCH \
        -Irtl/decode -I$(ROOT)/config/shared -I$(ROOT)/config/rv64gc --top-module cdawg_top $(LIBS) -CFLAGS "-O2 -std=c++17 -Wno-format -I$(SF)/source/include" -LDFLAGS $(SFB)/softfloat.a
$(B)/Vcdawg_top: $(RTL) rtl/decode/vfields.svh tb/main.cpp tb/iss.h tb/fpmodel.h Makefile $(SFB)/softfloat.a $(wildcard $(ROOT)/src/fpu/*.sv $(ROOT)/src/fpu/*/*.sv)
	verilator $(VFLAGS) $(TDEF) --Mdir $(B) $(RTL) tb/main.cpp
# SoftFloat is built here rather than in the submodule, to leave that clean
$(SFB)/softfloat.a:
	@test -f $(SF)/source/include/softfloat.h || { echo "run: git submodule update --init addins/berkeley-softfloat-3"; exit 1; }
	mkdir -p $(SFB) && cp $(SF)/build/Linux-x86_64-GCC/platform.h $(SFB)
	$(MAKE) -C $(SFB) -f $(SF)/build/Linux-x86_64-GCC/Makefile SOURCE_DIR=$(SF)/source SPECIALIZE_TYPE=RISCV softfloat.a > $(SFB)/log 2>&1
clean:
	rm -rf build build-small
.PHONY: clean
