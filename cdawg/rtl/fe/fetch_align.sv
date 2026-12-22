// fetch_align.sv - F3: finds the instructions in one or two fetched blocks and checks the branch predictions made for them
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module fetch_align import ooo_pkg::*; #(parameter int FH2 = 2*FH) (
  input  logic            clk, rst, flush,
  // from F2
  input  logic            go,
  input  logic            f2_flt, f2_fpf,
  input  logic [255:0]    iblk, iblk2,
  input  logic            f2_dual, f2_pair,    // the second block is valid; it is the target of a branch in the first one
  input  logic [63:0]     f2_pc, f2_pc2,
  input  logic [3:0]      c1_ofs,              // where that branch is
  input  logic            cut_v,               // taken branch that ends the fetch
  input  logic [4:0]      cut_ofs,
  input  logic [63:0]     cut_tgt,
  input  ftqid_t          f2_ftq,
  // F3
  input  logic            f3_go,
  input  logic [1:0][63:0] rast,               // top of the return stack at the start of each block
  output logic            f3_dual,
  output ftqid_t          f3_ftq1,
  output fbe_t [FH2-1:0]  em,                  // instructions, at the halfword where each ends
  output logic [FH2-1:0]  em_v,
  output logic            f3_fix, f3_fixtaken, // fetch went the wrong way
  output logic [63:0]     f3_fixpc, f3_fixepc,
  output btype_t          f3_fixbt,
  output ftqid_t          f3_ftq
);
  logic [511:0]  f3_d;
  logic          f3_pair;
  logic [63:0]   f3_pc, f3_pc2, f3_tgt;
  logic [3:0]    f3_cofs1;
  logic          f3_cv, f3_flt, f3_fpf;
  logic [4:0]    f3_cofs;
  logic          cy_v, cy_vn;                  // first half of an instruction that straddles blocks
  logic [15:0]   cy_h, cy_hn;
  logic [63:0]   cy_pc, cy_pcn;
  always_ff @(posedge clk)
    if (go) begin
      f3_flt <= f2_flt; f3_fpf <= f2_fpf; f3_d <= {iblk2, iblk}; f3_dual <= f2_dual; f3_pair <= f2_pair; f3_pc <= f2_pc; f3_pc2 <= f2_pc2; f3_cofs1 <= c1_ofs; f3_cv <= cut_v; f3_cofs <= cut_ofs; f3_tgt <= cut_tgt; f3_ftq1 <= f2_ftq;
    end

  typedef struct packed {logic cfi; logic direct; btype_t bt; logic [63:0] ofs;} pre_t;
  function automatic logic islink(input logic [4:0] r); return r == 5'd1 || r == 5'd5; endfunction
  function automatic pre_t predecode(input logic [31:0] i);
    predecode = '0;
    if (i[1:0] == 2'b11) case (i[6:0])
      7'b1101111: predecode = '{1'b1, 1'b1, islink(i[11:7]) ? BT_CALL : BT_JAL,
                                {{44{i[31]}}, i[19:12], i[20], i[30:21], 1'b0}};
      7'b1100111: predecode = '{1'b1, 1'b0, islink(i[11:7]) ? BT_ICALL : islink(i[19:15]) ? BT_RET : BT_IND, 64'b0};
      7'b1100011: predecode = '{1'b1, 1'b1, BT_COND, {{52{i[31]}}, i[7], i[30:25], i[11:8], 1'b0}};
      default: ;
    endcase else case ({i[1:0], i[15:13]})
      5'b01101: predecode = '{1'b1, 1'b1, BT_JAL,
                              {{53{i[12]}}, i[8], i[10:9], i[6], i[7], i[2], i[11], i[5:3], 1'b0}};
      5'b01110, 5'b01111: predecode = '{1'b1, 1'b1, BT_COND, {{56{i[12]}}, i[6:5], i[2], i[11:10], i[4:3], 1'b0}};
      5'b10100: if (i[6:2] == 0 && i[11:7] != 0)
                  predecode = '{1'b1, 1'b0, i[12] ? BT_ICALL : islink(i[11:7]) ? BT_RET : BT_IND, 64'b0};
      default: ;
    endcase
  endfunction

  always_comb begin
    logic stop, need;
    logic [15:0] h0;
    logic [63:0] p0, p, t;
    logic [31:0] in;
    logic        e, hi;
    pre_t        d;
    f3_fix = 0; f3_fixpc = '0; f3_fixepc = '0; f3_fixtaken = 0; f3_fixbt = BT_COND;
    em_v = '0; em = '0;
    need = cy_v; h0 = cy_h; p0 = cy_pc; stop = 0; f3_ftq = f3_ftq1;
    for (int h = 0; h < FH2; h++) begin
      logic c1, cut; logic [63:0] ep; ftqid_t fq;
      ep = {h >= FH ? f3_pc2[63:5] : f3_pc[63:5], 4'(h), 1'b0}; fq = f3_ftq1 + ftqid_t'(f3_pair && h >= FH);
      c1 = f3_pair && h == int'(f3_cofs1); cut = c1 || (f3_cv && h == int'(f3_cofs));
      p = ep; e = 0; in = {16'b0, f3_d[h*16 +: 16]}; d = '0; t = '0; hi = 0;
      if (h == FH && f3_pair && !f3_fix) begin stop = 0; need = 0; end
      if ((h < FH ? h >= int'(f3_pc[4:1]) : f3_dual && (!f3_pair || h - FH >= int'(f3_pc2[4:1]))) && !stop) begin
        if (need) begin e = 1; in = {f3_d[h*16 +: 16], h0}; p = p0; need = 0; hi = 1; end
        else if (f3_d[h*16 +: 2] != 2'b11) e = 1;
        else begin need = 1; h0 = f3_d[h*16 +: 16]; p0 = p; end
        em[h].flt = f3_flt; em[h].fpf = f3_fpf; em[h].fhi = hi; em[h].instr = in; em[h].rvc = in[1:0] != 2'b11; em[h].pc = p; em[h].ftq = fq; em[h].eofs = 4'(h);
        em_v[h] = e;
        if (e) begin d = predecode(in); t = p + d.ofs; end
        if (cut) begin
          stop = 1; f3_ftq = fq;
          f3_fixepc = ep;
          if (!d.cfi) begin f3_fix = 1; f3_fixpc = f3_fixepc + 64'd2; end    // BTB aliased onto a non-branch
          else begin
            em[h].ptaken = 1; em[h].ptgt = d.direct ? t : c1 ? f3_pc2 : f3_tgt;
            if (d.direct && t != (c1 ? f3_pc2 : f3_tgt)) begin f3_fix = 1; f3_fixpc = t; f3_fixtaken = 1; f3_fixbt = d.bt; end
          end
        end else if (d.cfi && (d.bt == BT_JAL || d.bt == BT_CALL || d.bt == BT_RET)) begin
          // an unconditional transfer the BTB missed
          stop = 1; f3_fix = 1; f3_fixtaken = 1; f3_fixbt = d.bt; f3_ftq = fq;
          f3_fixpc = d.direct ? t : rast[f3_pair && h >= FH];
          f3_fixepc = ep;
          em[h].ptaken = 1; em[h].ptgt = f3_fixpc;
        end
      end
    end
    cy_vn = need && !(f3_cv && !f3_fix) && !f3_fixtaken; cy_hn = h0; cy_pcn = p0;
    if (!f3_go) f3_fix = 0;
  end
  always_ff @(posedge clk)
    if (rst || flush) cy_v <= 0;
    else if (f3_go) begin cy_v <= cy_vn; cy_h <= cy_hn; cy_pc <= cy_pcn; end
endmodule
