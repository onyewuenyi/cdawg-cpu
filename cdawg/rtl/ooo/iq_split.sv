// iq_split.sv - one small issue queue per port instead of one large one
// Each selects a single instruction, so no port waits for another's choice.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module iq_split import ooo_pkg::*; #(parameter int N = 16, NENQ = DW, NP = 4, NW = 9, NS = 3, NE = 1) (
  input  logic                    clk, rst,
  input  logic                    flush_all,
  input  redir_kill_t             kill,
  input  logic [NENQ-1:0]         want,                 // candidates, oldest first
  output logic [NENQ-1:0]         take,                 // those that enter: all before the first that has no room
  input  uop_t [NENQ-1:0]         enq,
  input  logic [NENQ-1:0][NSRC-1:0] enq_r,
  input  logic [NENQ-1:0][NP-1:0] enq_ports,
  input  logic [NW-1:0]           wk_v,
  input  preg_t [NW-1:0]          wk_p,
  input  logic [NE-1:0]           ew_v = '0,            // early wakes, and the operands they are for: see iq
  input  preg_t [NE-1:0]          ew_p = '0,
  input  logic [NENQ-1:0][NS-1:0] enq_l = '0,
  input  logic [NLD-1:0]          sp_v, sp_bad,
  input  preg_t [NLD-1:0]         sp_p, sp_bp,
  input  logic [NP-1:0]           port_ok,
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  logic [NP-1:0][NENQ-1:0]    ev;
  logic [NP-1:0][$clog2(N):0] cnt;
  // steering: the least occupied queue that can execute it, the highest of equals (the integer ports that take branches are the
  // lowest); an instruction without room waits in the dispatch buffer, and so do those after it
  always_comb begin
    logic [NP-1:0][$clog2(N)+1:0] c; logic stop;
    ev = '0; take = '0; stop = 0;
    for (int p = 0; p < NP; p++) c[p] = ($clog2(N)+2)'(cnt[p]);
    for (int e = 0; e < NENQ; e++) if (want[e] && !stop) begin
      int b;
      b = -1;
      for (int p = NP-1; p >= 0; p--) if (enq_ports[e][p] && (b < 0 || c[p] < c[b])) b = p;
      if (b >= 0) begin
        if (c[b] >= ($clog2(N)+2)'(N)) stop = 1;
        else begin ev[b][e] = 1; take[e] = 1; c[b] = c[b] + 1; end
      end
    end
  end
  for (genvar p = 0; p < NP; p++) begin : q
    iq #(.N(N), .NENQ(NENQ), .NP(1), .NW(NW), .NS(NS), .NE(NE)) u(.clk, .rst, .flush_all, .kill, .enq_v(ev[p]), .enq, .enq_r, .enq_ports('1),
      .ready(), .room(), .wk_v, .wk_p, .ew_v, .ew_p, .enq_l, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(port_ok[p]), .iss_v(iss_v[p]), .iss(iss[p]));
    assign cnt[p] = u.cnt;
  end
endmodule
