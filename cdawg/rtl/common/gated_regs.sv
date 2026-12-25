// gated_regs.sv - a group of data registers that is only clocked when en is set
//   GATE = 0        clocked every cycle, en ignored
//   GATE = 1        clock enable: simulation and FPGA
//   + CDAWG_ASIC    one clock gate for the group
// With gating off q changes every cycle, with it on q holds: nothing may read q unless en was set the cycle before.  Check builds
// without CDAWG_ASIC put random data in q instead of holding it, so that such a read changes the outcome.  Not for valid bits or other control.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module gated_regs #(parameter type T = logic, parameter bit GATE = 0) (
  input  logic clk, en,
  input  T     d,
  output T     q
);
  if (!GATE) begin : free
    always_ff @(posedge clk) q <= d;
  end else begin : gated
`ifdef CDAWG_ASIC
    logic gclk;
    clock_gate cg(.clk, .en, .test_en(1'b0), .gclk);           // scan insertion connects test_en
    always_ff @(posedge gclk) q <= d;
`elsif CDAWG_CHECK
    localparam int NR = ($bits(T) + 31) / 32;
    logic [NR-1:0][31:0] junk;
    always_ff @(posedge clk) begin
      for (int i = 0; i < NR; i++) junk[i] <= $urandom;
      q <= en ? d : T'(junk);
    end
`else
    always_ff @(posedge clk) if (en) q <= d;
`endif
  end
`ifdef CDAWG_CHECK
  // for run_gating.sh: registers in the group, cycles in which they are needed, cycles
  longint n_en = 0, n = 0;
  always_ff @(posedge clk) begin n <= n + 1; if (en) n_en <= n_en + 1; end
  final if (GATE) $display("gate %m %0d %0d %0d", $bits(T), n_en, n);
`endif
endmodule
