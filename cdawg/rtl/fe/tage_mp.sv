// tage_mp.sv - TAGE direction predictor making NS predictions per fetch block
// Each branch slot of a block has its own bank of tables, so a block can hold several
// conditional branches.  The last slot's bank is small, as few blocks use that slot.
// History is a path history of taken transfers, supplied by the front end.  Training
// re-reads the tables with the history saved in the fetch target queue, so nothing but
// that history has to travel with a branch.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module tage_mp import ooo_pkg::*; (
  input  logic             clk, rst,
  input  logic [63:0]      rpc,                // block to predict next cycle
  input  hist_t            rhist,
  input  logic [63:0]      rpc2,               // and the block after it
  input  hist_t            rhist2,
  output logic [1:0][NS-1:0] pred,           // [1]: for rpc2
  input  logic             uv,                 // train one branch
  input  logic [63:0]      upc,
  input  hist_t            uhist,
  input  logic [2:0]       uslot,
  input  logic             unew,               // a branch got this slot: begin with the direction that it took
  input  logic             utaken, umisp
);
  localparam int NT = 6, IDX = TAGEI, TAG = 11, BIDX = 13, IDXX = BSETX + 1;      // IDXX: the last slot's
  localparam int E  = TAG + 3 + 2;
  function automatic int hlen(input int t);
    case (t) 0: return 6; 1: return 14; 2: return 28; 3: return 56; 4: return 110; default: return HL; endcase
  endfunction
  // XOR-fold the most recent len history bits to w bits
  function automatic logic [15:0] fold(input hist_t h, input int len, input int w);
    hist_t m;
    m = (len >= HL) ? h : (h & ((HL'(1) << len) - HL'(1)));
    fold = '0;
    for (int i = 0; i < len; i += w) fold ^= 16'(m >> i);
    fold &= (16'd1 << w) - 16'd1;
  endfunction
  function automatic logic [IDX-1:0] fidx(input logic [63:0] pc, input hist_t h, input int t);
    logic [IDX-1:0] f;
    f = IDX'(fold(h, hlen(t), IDX));
    return {(IDX-1)'(pc[6 +: IDX] ^ pc[6+IDX +: IDX] ^ IDX'(pc[63:6] >> (t+1))) ^ f[IDX-1:1], pc[5] ^ f[0]};
  endfunction
  function automatic logic [TAG-1:0] ftag(input logic [63:0] pc, input hist_t h, input int t);
    return pc[5 +: TAG] ^ pc[5+TAG +: TAG] ^ TAG'(fold(h, hlen(t), TAG)) ^ TAG'(fold(h, hlen(t), TAG-1) << 1);
  endfunction

  logic [E-1:0]   tab [NT][((NS-1) << IDX) + (1 << IDXX)];
  logic [1:0]     base [((NS-1) << BIDX) + (1 << BSETX)];
  function automatic int tx(input logic [2:0] s, input logic [IDX-1:0] i); return slotix(s, int'(i), IDX, IDXX); endfunction
  function automatic int bx(input logic [2:0] s, input logic [BIDX-1:0] i); return slotix(s, int'(i), BIDX, BSETX); endfunction
  // Consecutive blocks differ in the lowest index bit, which mixes in only the history they share, so two single-ported banks can serve
  // both.  Following two taken branches per cycle needs a second read port or a second copy.
  logic [IDX-1:0] ri [2][NT], ui [NT];
  logic [TAG-1:0] rt [2][NT], ut [NT];
  logic [BIDX-1:0] rb [2];
  logic [3:0]     usealt;
  logic [7:0]     lfsr;

  always_ff @(posedge clk) begin
    for (int k = 0; k < 2; k++) begin
      for (int t = 0; t < NT; t++) begin ri[k][t] <= fidx(k == 0 ? rpc : rpc2, k == 0 ? rhist : rhist2, t); rt[k][t] <= ftag(k == 0 ? rpc : rpc2, k == 0 ? rhist : rhist2, t); end
      rb[k] <= k == 0 ? rpc[5 +: BIDX] : rpc2[5 +: BIDX];
    end
  end
  always_comb
    for (int k = 0; k < 2; k++) for (int s = 0; s < NS; s++) begin
      logic p, a, weak_;
      p = base[bx(3'(s), rb[k])][1]; a = p; weak_ = 1'b0;
      for (int t = 0; t < NT; t++) begin
        logic [E-1:0] e;
        e = tab[t][tx(3'(s), ri[k][t])];
        if (e[E-1:5] == rt[k][t]) begin
          a = p; p = e[4];
          weak_ = (e[4:2] == 3'd3 || e[4:2] == 3'd4) && e[1:0] == 0;
        end
      end
      pred[k][s] = (weak_ && usealt[3]) ? a : p;
    end

  // ---- training ----
  logic [E-1:0] ue [NT];
  logic         uhit, up, ua, uweak;
  logic [2:0]   uprov;
  wire  [31:0]  ub = bx(uslot, upc[5 +: BIDX]);      // its entry of the base table
  always_comb begin
    for (int t = 0; t < NT; t++) begin
      ui[t] = fidx(upc, uhist, t); ut[t] = ftag(upc, uhist, t);
      ue[t] = tab[t][tx(uslot, ui[t])];
    end
    uhit = 0; uprov = 0; uweak = 0;
    up = base[ub][1]; ua = up;
    for (int t = 0; t < NT; t++)
      if (ue[t][E-1:5] == ut[t]) begin
        ua = up; up = ue[t][4]; uhit = 1; uprov = 3'(t);
        uweak = (ue[t][4:2] == 3'd3 || ue[t][4:2] == 3'd4) && ue[t][1:0] == 0;
      end
  end
  always_ff @(posedge clk)
    if (rst) begin
      usealt <= 4'd8; lfsr <= 8'h1;
      for (int i = 0; i < $size(base); i++) base[i] <= 2'd1;
      for (int t = 0; t < NT; t++) for (int i = 0; i < $size(tab[t]); i++) tab[t][i] <= '0;
    end else if (unew) base[ub] <= 2'd2;
    else if (uv) begin
      logic done, any, one;
      lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
      if (uhit) begin
        logic [2:0] c; logic [1:0] u;
        c = ue[uprov][4:2]; u = ue[uprov][1:0];
        if (utaken && c != 7) c = c + 1; else if (!utaken && c != 0) c = c - 1;
        if (up != ua) begin
          if (up == utaken && u != 3) u = u + 1; else if (up != utaken && u != 0) u = u - 1;
          if (uweak) begin
            if (ua == utaken && usealt != 15) usealt <= usealt + 1;
            else if (ua != utaken && usealt != 0) usealt <= usealt - 1;
          end
        end
        tab[uprov][tx(uslot, ui[uprov])] <= {ut[uprov], c, u};
      end
      if (!uhit || uweak) begin
        logic [1:0] b;
        b = base[ub];
        if (utaken && b != 3) b = b + 1; else if (!utaken && b != 0) b = b - 1;
        base[ub] <= b;
      end
      // a misprediction claims a not-useful entry in each of two tables with longer histories, which learns faster than one
      if (umisp) begin
        done = 0; any = 0; one = 0;
        for (int t = 0; t < NT; t++)
          if ((!uhit || t > int'(uprov)) && ue[t][1:0] == 0) any = 1;
        for (int t = 0; t < NT; t++)
          if ((!uhit || t > int'(uprov)) && !done) begin
            if (!any) tab[t][tx(uslot, ui[t])] <= {ue[t][E-1:2], ue[t][1:0] - 2'd1};
            else if (ue[t][1:0] == 0) begin
              if (!(lfsr[1:0] == 0 && t < NT-1 && ue[(t+1) % NT][1:0] == 0)) begin  // sometimes skip ahead
                tab[t][tx(uslot, ui[t])] <= {ut[t], utaken ? 3'd4 : 3'd3, 2'd0};
                done = one; one = 1;
              end
            end
          end
      end
    end
endmodule
