// ibuf.sv - instruction buffer between fetch and decode
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module ibuf import ooo_pkg::*; #(parameter int FH2 = 2*FH) (
  input  logic            clk, rst, flush,
  input  logic            push,
  input  fbe_t [FH2-1:0]  em,
  input  logic [FH2-1:0]  em_v,
  input  logic [2:0]      ib_pop,
  output fbe_t [DW-1:0]   ib_out,
  output logic [DW-1:0]   ib_v,
  output logic [IBL:0]    ibn                  // entries in use
);
  fbe_t          ib [NIB];
  logic [IBL:0]  ibw, ibr;
  assign ibn = ibw - ibr;
  always_comb
    for (int i = 0; i < DW; i++) begin
      ib_out[i] = ib[IBL'(ibr + (IBL+1)'(i))];
      ib_v[i]   = ibn > (IBL+1)'(i);
    end
  always_ff @(posedge clk)
    if (rst || flush) begin ibw <= 0; ibr <= 0; end
    else begin
      ibr <= ibr + (IBL+1)'(ib_pop);
      if (push) begin
        logic [IBL:0] w;
        w = ibw;
        for (int h = 0; h < FH2; h++) if (em_v[h]) begin ib[w[IBL-1:0]] <= em[h]; w = w + 1; end
        ibw <= w;
      end
    end
endmodule
