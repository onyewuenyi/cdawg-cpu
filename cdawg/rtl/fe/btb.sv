// btb.sv - branch target buffer: up to NS branches per 32-byte block, read for two blocks per cycle
// Few blocks need the last slot, so it has few entries.  Without it, five taken branches in one block pushed each other out again and again,
// and each time lost what the direction predictor had learnt, whose tables are banked by slot
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module btb import ooo_pkg::*; (
  input  logic            clk, rst,
  input  logic [BSET-1:0] set1, set2,
  output btb_t [NS-1:0]   be1, be2,
  // training: where the committed branch u is, or which slot it gets (u_new)
  input  logic            u_v,
  input  train_t          u,
  output logic            u_found, u_new,
  output logic [2:0]      uslot,
  input  logic            nb_v,              // fetch found no branch where an entry says that there is one
  input  logic [63:0]     nb_pc
);
  btb_t                  btb [((NS-1) << BSET) + (1 << BSETX)];
  logic [BSET-BSETX-1:0] xset [1 << BSETX];  // the last slot's entries are shared by several sets: the rest of the set's number
  logic [6:0]            ulf;                // pseudo-random replacement
  function automatic btb_t [NS-1:0] rd(input logic [BSET-1:0] set);
    for (int s = 0; s < NS; s++) rd[s] = btb[slotix(3'(s), int'(set), BSET, BSETX)];
    if (xset[set[BSETX-1:0]] != set[BSET-1:BSETX]) rd[NS-1].v = 0;
  endfunction
  always_comb begin be1 = rd(set1); be2 = rd(set2); end
  // An entry without a branch is dropped, or it would send fetch the wrong way every time: its tag does not hold the whole address, and
  // code can change.  That waits for a cycle without training, and the last one found counts
  logic           dr_v;
  logic [63:0]    dr_pc;
  wire  [63:0]    ua = u_v ? u.epc : dr_pc;
  wire [BSET-1:0] us = ua[5 +: BSET];
  btb_t [NS-1:0]  ue;
  logic [NS-1:0]  own;                       // holds a branch of this block
  // A new branch gets an empty slot, else one of another block, else the last one if that is not its own block's.  With branches of its
  // own block in all of them it gets one only one time in eight, so that most of them keep their place
  always_comb begin
    ue = rd(us); u_found = 0;
    for (int s = 0; s < NS; s++) own[s] = ue[s].v && ue[s].tag == ua[5+BSET +: BTAG];
    uslot = own[NS-1] ? 3'(int'(ulf[3:0]) % NS) : 3'(NS-1);
    for (int k = NS-2; k >= 0; k--) begin
      int s; s = (k + int'(ulf[1:0])) % (NS-1);
      if (!own[s]) uslot = 3'(s);
    end
    for (int s = NS-2; s >= 0; s--) if (!ue[s].v) uslot = 3'(s);
    for (int s = 0; s < NS; s++) if (own[s] && ue[s].ofs == ua[4:1]) begin u_found = 1; uslot = 3'(s); end
    u_new = u_v && u.taken && !u_found && (!(&own) || ulf[6:4] == 0);
  end
  always_ff @(posedge clk)
    if (rst) begin
      ulf <= 1; dr_v <= 0;
      for (int i = 0; i < $size(btb); i++) btb[i] <= '0;
      for (int i = 0; i < $size(xset); i++) xset[i] <= '0;
    end else begin
      if (nb_v) begin dr_v <= 1; dr_pc <= nb_pc; end else if (!u_v) dr_v <= 0;
      if (u_v) ulf <= {ulf[5:0], ulf[6] ^ ulf[5]};
      // only transfers that have been taken get a BTB entry
      if (u_new || (u_v && u_found && u.taken)) begin
        btb[slotix(uslot, int'(us), BSET, BSETX)] <= '{1'b1, ua[5+BSET +: BTAG], ua[4:1], u.bt, u.tgt[47:0]};
        if (uslot == 3'(NS-1)) xset[us[BSETX-1:0]] <= us[BSET-1:BSETX];
      end
      if (dr_v && !u_v && u_found) btb[slotix(uslot, int'(us), BSET, BSETX)].v <= 0;
    end
endmodule
