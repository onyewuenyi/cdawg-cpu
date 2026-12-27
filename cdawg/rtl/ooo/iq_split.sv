// iq_split.sv - issue queues for one kind of work: some that serve several ports each, then one for each port that is left
// An operation is given to a queue when it enters, and leaves by a port of that queue.  With a queue for each ALU one of them often had
// two operations ready while the next had none; a pair of ports evens most of that out.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module iq_split import ooo_pkg::*; #(parameter int N = 16, NL = N, PQ = 2, NQ = 1, NENQ = DW, NP = 4, NW = 9, NS = 3, NE = 1) (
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
  input  logic                    hold = 0,             // see iq
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  // NQ queues of N entries serve PQ ports each, the lowest ones; the other ports have a queue of NL entries each
  localparam int NG_ = NQ + NP - NQ*PQ, CL = $clog2((N > NL ? N : NL) + 1) + 1;
  function automatic int p0(input int g); return g < NQ ? PQ*g : g + NQ*(PQ-1); endfunction            // its first port
  logic [NG_-1:0][NENQ-1:0]   ev;
  logic [NG_-1:0][CL-1:0]     cnt;
  // steering: the queue with the fewest operations of those that can take it, the highest of equals (the integer ports that take
  // branches are the lowest); an instruction without room waits in the dispatch buffer, and so do those after it
  always_comb begin
    logic [NG_-1:0][CL-1:0] c; logic stop;
    ev = '0; take = '0; stop = 0; c = cnt;
    for (int e = 0; e < NENQ; e++) if (want[e] && !stop) begin
      int b;
      b = -1;
      for (int g = NG_-1; g >= 0; g--) begin
        logic can;
        can = 0;
        for (int p = p0(g); p < p0(g+1); p++) if (enq_ports[e][p]) can = 1;
        if (can && (b < 0 || c[g] < c[b])) b = g;
      end
      if (b >= 0) begin
        if (c[b] >= CL'(b < NQ ? N : NL)) stop = 1;
        else begin ev[b][e] = 1; take[e] = 1; c[b] = c[b] + 1; end
      end
    end
  end
  for (genvar g = 0; g < NG_; g++) begin : q
    localparam int P = p0(g), W = g < NQ ? PQ : 1;
    logic [NENQ-1:0][W-1:0] ep;
    always_comb for (int e = 0; e < NENQ; e++) ep[e] = enq_ports[e][P +: W];
    iq #(.N(g < NQ ? N : NL), .NENQ(NENQ), .NP(W), .NW(NW), .NS(NS), .NE(NE), .PAIR(W == 2)) u(.clk, .rst, .flush_all, .kill, .enq_v(ev[g]), .enq, .enq_r, .enq_ports(ep),
      .ready(), .room(), .wk_v, .wk_p, .ew_v, .ew_p, .enq_l, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(port_ok[P +: W]), .hold, .iss_v(iss_v[P +: W]), .iss(iss[P +: W]));
    assign cnt[g] = CL'(u.cnt);
  end
endmodule
