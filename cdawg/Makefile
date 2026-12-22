# Build the CDAWG core simulator:  source ../cdawg-env.sh && make
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
ROOT := $(abspath ..)
RTL  := $(ROOT)/src/cvw.sv $(ROOT)/src/ifu/decompress.sv $(addprefix rtl/,ooo_pkg.sv tage_mp.sv frontend.sv decoder.sv \
        iq.sv exec_units.sv csr.sv lsu.sv l2.sv core.sv cdawg_top.sv)
VFLAGS := --cc --exe --build -j 10 -O3 --x-assign fast --x-initial fast --noassert -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-LATCH \
        -I$(ROOT)/config/shared -I$(ROOT)/config/rv64gc --top-module cdawg_top -CFLAGS "-O2 -std=c++17 -Wno-format"
build/Vcdawg_top: $(RTL) tb/main.cpp tb/iss.h Makefile
	verilator $(VFLAGS) --Mdir build $(RTL) tb/main.cpp
clean:
	rm -rf build
.PHONY: clean
