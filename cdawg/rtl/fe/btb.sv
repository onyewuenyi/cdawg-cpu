// btb.sv - branch target buffer: up to NS branches per 32-byte block, read for two blocks per cycle
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module btb import ooo_pkg::*; (
  input  logic            clk, rst,
  input  logic [BSET-1:0] set1, set2,
  output btb_t [NS-1:0]   be1, be2,
  // training: where the committed branch u is, or which slot it replaces
  input  logic            u_v,
  input  train_t          u,
  output logic            u_found,
  output logic [1:0]      uslot
);
  btb_t       btb [NS][1 << BSET];
  logic [1:0] uvict;
  logic [3:0] ulf;                           // pseudo-random replacement
  always_comb for (int s = 0; s < NS; s++) begin be1[s] = btb[s][set1]; be2[s] = btb[s][set2]; end
  always_comb begin
    u_found = 0; uslot = 0; uvict = ulf[1:0];
    for (int s = NS-1; s >= 0; s--) begin
      btb_t b;
      b = btb[s][u.epc[5 +: BSET]];
      if (!(b.v && b.tag == u.epc[5+BSET +: BTAG])) uvict = 2'(s);
      else if (b.ofs == u.epc[4:1]) begin u_found = 1; uslot = 2'(s); end
    end
  end
  always_ff @(posedge clk)
    if (rst) begin
      ulf <= 1;
      for (int s = 0; s < NS; s++) for (int i = 0; i < (1 << BSET); i++) btb[s][i] <= '0;
    end else if (u_v) begin
      ulf <= {ulf[2:0], ulf[3] ^ ulf[2]};
      // only transfers that have been taken get a BTB entry
      if (u.taken) btb[u_found ? uslot : uvict][u.epc[5 +: BSET]] <=
        '{1'b1, u.epc[5+BSET +: BTAG], u.epc[4:1], u.bt, u.tgt[47:0]};
    end
endmodule
