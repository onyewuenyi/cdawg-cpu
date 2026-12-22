// two_taken_pred.sv - guesses, with the block to fetch next, where that block will end and which one follows it,
// so that fetch can follow two taken branches per cycle.  With NXL = 0 the second block is always the next one in memory.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module two_taken_pred import ooo_pkg::*; (
  input  logic            clk, rst,
  input  logic            f2_go, rec_v, f2_v,  // the block in F2 leaves; a redirect replaces it
  input  logic [63:0]     f2_pc, f2_pc2,
  input  hist_t           f2_hist2,
  input  logic            c1_v,                // how the first block in F2 really ended
  input  logic [3:0]      c1_ofs,
  input  logic [63:0]     c1_tgt,
  input  logic [63:0]     npc,                 // next block, and the path history before it
  input  hist_t           nhist,
  output logic            ntwo,                // it is expected to end at ngofs in a branch to npc2
  output logic [3:0]      ngofs,
  output logic [63:0]     npc2,
  output hist_t           nhist2
);
  typedef struct packed {logic [1:0] conf; logic [9:0] tag; logic [3:0] ofs; logic [10:0] tgt;} nx_t;      // tag: of the first block; tgt: in its page
  function automatic logic [9:0] nxtag(input logic [63:0] p); return p[10:1] ^ p[20:11] ^ p[30:21]; endfunction
  if (NXL != 0) begin : nxt
    nx_t               t [1 << NXL];
    logic [NXL-1:0]    k, pk;                 // index for the fetch now, and for the one before it
    logic              pk_v;                  // the fetch now followed that one directly
    nx_t               e, o;
    assign e = t[k]; assign o = t[pk];
    function automatic logic [NXL-1:0] idx(input logic [63:0] p, input hist_t h);
      logic [NXL-1:0] f; f = NXL'(p >> 1) ^ NXL'(p >> (NXL + 1));
      for (int i = 0; i < 24; i += NXL) f ^= NXL'(24'(h) >> i);
      return f;
    endfunction
    assign ntwo = f2_go && !rec_v && e.conf[1] && e.tag == nxtag(npc);
    assign ngofs = e.ofs;
    assign npc2 = !(f2_go && !rec_v) ? (f2_v && !rec_v && !rst ? f2_pc2 : {npc[63:5] + 59'd1, 5'b0}) : ntwo ? {npc[63:12], e.tgt, 1'b0} : {npc[63:5] + 59'd1, 5'b0};
    assign nhist2 = !(f2_go && !rec_v) ? (f2_v && !rec_v && !rst ? f2_hist2 : nhist) : ntwo ? push_hist(nhist, {npc[63:5], e.ofs, 1'b0}, npc2) : nhist;
    // learn how the first block fetched now ended.  A block that ends at once in its second half is better read with the next one
    wire fits = c1_v && c1_tgt[63:12] == f2_pc[63:12] && (c1_tgt[7:5] != f2_pc[7:5] || c1_tgt[11:8] == f2_pc[11:8]);
    always_ff @(posedge clk) begin
      k <= idx(npc, nhist); 
      if (rst || rec_v) pk_v <= 0; else if (f2_go) begin pk_v <= 1; pk <= k; end
      if (rst) for (int i = 0; i < (1 << NXL); i++) t[i] <= '0;
      else if (f2_go && pk_v && !rec_v) begin
        if (o.tag == nxtag(f2_pc) && fits && o.ofs == c1_ofs && o.tgt == c1_tgt[11:1]) begin if (o.conf != 3) t[pk].conf <= o.conf + 1; end
        else if (o.conf != 0) t[pk].conf <= o.conf - 1;
        else if (fits) t[pk] <= '{2'd2, nxtag(f2_pc), c1_ofs, c1_tgt[11:1]};
      end
    end
  end else begin : nonxt
    assign ntwo = 0; assign ngofs = 0; assign npc2 = {npc[63:5] + 59'd1, 5'b0}; assign nhist2 = nhist;
  end
endmodule
