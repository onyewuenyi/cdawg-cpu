// rob.sv - reorder buffer: every instruction in flight, in program order, and how far it has got
// The CW oldest entries are visible all the time; core.sv decides which of them commit.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module rob import ooo_pkg::*; #(parameter int ND = 1, NF = 1, NB = 1) (
  input  logic               clk, rst,
  // dispatch
  input  logic               ren_go,
  input  logic [DW-1:0]      dqv,
  input  uop_t [DW-1:0]      ru,
  // results
  input  logic [ND-1:0]      dn_v,             // executed
  input  robid_t [ND-1:0]    dn_rob,
  input  logic [NF-1:0]      ff_v,             // floating-point flags
  input  robid_t [NF-1:0]    ff_rob,
  input  logic [NF-1:0][4:0] ff_d,
  input  logic [NALU-1:0]    br_v, br_taken, br_misp,
  input  robid_t [NALU-1:0]  br_rob,
  input  xlen_t [NALU-1:0]   br_tgt,
  input  logic [NLD:0]       lx_v,             // address exceptions
  input  robid_t [NLD:0]     lx_rob,
  input  xlen_t [NLD:0]      lx_tval,
  input  logic [NLD:0][4:0]  lx_cause,
  input  logic [NB-1:0]      bn_v,             // vector operation needs the serial unit
  input  robid_t [NB-1:0]    bn_rob,
  input  logic [1:0]         viol_v,           // load must be executed again
  input  robid_t [1:0]       viol_rob,
  input  logic [NLQ-1:0]     lost_v,           // so must these, by load queue entry
  input  robid_t [NLQ-1:0]   lost_rob,
  input  logic [NSTD-1:0]    sd_v,             // store data
  input  robid_t [NSTD-1:0]  sd_rob,
  // the instruction at the head, from the serial unit
  input  logic               hd_v, hd_exc, hd_ffv,
  input  logic [4:0]         hd_cause, hd_ff,
  input  xlen_t              hd_tval,
  input  logic               hc_v,             // correct its exception cause, after the page walk made for it
  input  logic [4:0]         hc_cause,
  // commit and recovery
  input  logic [3:0]         nc,
  input  logic               cf,
  input  redir_kill_t        kill,
  output robid_t             rob_head, rob_tail,
  output uop_t [CW-1:0]      cw,
  output rstat_t [CW-1:0]    cr
);
  uop_t   rb [NROB];
  rstat_t st [NROB];
  wire [ROBL-1:0] hi = rob_head[ROBL-1:0];
  always_comb for (int i = 0; i < CW; i++) begin cw[i] = rb[ROBL'(hi + ROBL'(i))]; cr[i] = st[ROBL'(hi + ROBL'(i))]; end
  always_ff @(posedge clk)
    if (rst) begin rob_head <= 0; rob_tail <= 0; end
    else begin
      logic [3:0] n;
      for (int p = 0; p < ND; p++) if (dn_v[p]) st[dn_rob[p][ROBL-1:0]].done_a <= 1;
      for (int p = 0; p < NF; p++) if (ff_v[p]) st[ff_rob[p][ROBL-1:0]].ff <= ff_d[p];
      for (int p = 0; p < NALU; p++) if (br_v[p]) begin
        st[br_rob[p][ROBL-1:0]].taken <= br_taken[p]; st[br_rob[p][ROBL-1:0]].tgt <= br_tgt[p]; st[br_rob[p][ROBL-1:0]].misp <= br_misp[p];
      end
      for (int p = 0; p <= NLD; p++) if (lx_v[p]) begin
        st[lx_rob[p][ROBL-1:0]].done_a <= 1; st[lx_rob[p][ROBL-1:0]].exc <= 1;
        st[lx_rob[p][ROBL-1:0]].tval <= lx_tval[p]; st[lx_rob[p][ROBL-1:0]].cause <= lx_cause[p];
      end
      for (int p = 0; p < NB; p++) if (bn_v[p]) st[bn_rob[p][ROBL-1:0]].bnc <= 1;
      for (int p = 0; p < 2; p++) if (viol_v[p]) st[viol_rob[p][ROBL-1:0]].replay <= 1;
      if (|lost_v) for (int i = 0; i < NLQ; i++) if (lost_v[i]) st[lost_rob[i][ROBL-1:0]].replay <= 1;
      for (int p = 0; p < NSTD; p++) if (sd_v[p]) st[sd_rob[p][ROBL-1:0]].done_b <= 1;
      if (hd_v) begin
        st[hi].done_a <= 1; st[hi].exc <= hd_exc; st[hi].cause <= hd_cause; st[hi].tval <= hd_tval;
        if (hd_ffv) st[hi].ff <= hd_ff;
      end
      if (hc_v) st[hi].cause <= hc_cause;
      n = 0;
      if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i]) begin
          logic [ROBL-1:0] x;
          x = ru[i].rob[ROBL-1:0]; n = n + 1;
          rb[x] <= ru[i];
          st[x].done_a <= ru[i].fu == FU_NONE; st[x].done_b <= ru[i].fu != FU_ST;
          st[x].exc <= ru[i].exc; st[x].cause <= ru[i].cause; st[x].replay <= 0; st[x].bnc <= 0; st[x].misp <= 0; st[x].ff <= 0;
          st[x].tval <= ru[i].cause == 5'd2 ? 64'(ru[i].imm) : ru[i].cause inside {5'd1, 5'd12} ? ru[i].pc + 64'(ru[i].imm) : ru[i].cause == 5'd3 ? ru[i].pc : '0;
      end
      rob_head <= rob_head + robid_t'(nc);
      rob_tail <= cf ? rob_head : kill.valid ? kill.rob + 1'b1 : rob_tail + robid_t'(n);
    end
endmodule
