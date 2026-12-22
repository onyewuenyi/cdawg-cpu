// iq.sv - out-of-order issue queue with an age matrix; every port issues its oldest ready candidate
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module iq import ooo_pkg::*; #(parameter int N = 32, NENQ = DW, NP = 4, NW = 9) (
  input  logic                    clk, rst,
  input  logic                    flush_all,
  input  redir_kill_t             kill,
  input  logic [NENQ-1:0]         enq_v,
  input  uop_t [NENQ-1:0]         enq,
  input  logic [NENQ-1:0]         enq_r1, enq_r2, enq_r3, // operands already available
  input  logic [NENQ-1:0][NP-1:0] enq_ports,
  output logic                    ready,                 // room for a full group
  input  logic [NW-1:0]           wk_v,
  input  preg_t [NW-1:0]          wk_p,
  // a load about to look up the cache wakes its dependents early; if it then gives no data they are held back
  input  logic [NLD-1:0]          sp_v, sp_bad,          // sp_bad: the load woken for in the previous cycle has no data
  input  preg_t [NLD-1:0]         sp_p, sp_bp,
  input  logic [NP-1:0]           port_ok,
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  uop_t         q    [N];
  logic [N-1:0] v, r1, r2, r3;
  logic [N-1:0] older [N];                 // older[i][j]: j entered before i
  logic [NP-1:0] ports [N];
  logic [N-1:0] sel [NP];
  logic [N-1:0] b1, b2, b3;                // operand was promised but did not arrive
  logic [$clog2(N):0] cnt;

  always_comb begin
    b1 = '0; b2 = '0; b3 = '0;
    for (int i = 0; i < N; i++) for (int w = 0; w < NLD; w++) if (sp_bad[w]) begin
      if (sp_bp[w] == q[i].ps1) b1[i] = 1;
      if (sp_bp[w] == q[i].ps2) b2[i] = 1;
      if (sp_bp[w] == q[i].ps3) b3[i] = 1;
    end
  end
  wire [N-1:0] bad = b1 | b2 | b3;

  always_comb begin
    logic [N-1:0] c, taken;
    taken = '0;
    for (int p = 0; p < NP; p++) begin
      for (int i = 0; i < N; i++) c[i] = v[i] && r1[i] && r2[i] && r3[i] && ports[i][p] && !taken[i] && port_ok[p];
      iss_v[p] = |c; iss[p] = '0; sel[p] = '0;
      if (|c)
        for (int i = 0; i < N; i++)
          if (c[i] && (older[i] & c) == '0) begin sel[p][i] = 1; iss[p] = q[i]; end
      taken |= sel[p];
      if (|(sel[p] & bad)) begin iss_v[p] = 0; sel[p] = '0; end       // late cancel: it stays in the queue
    end
    cnt = '0;
    for (int i = 0; i < N; i++) cnt += ($clog2(N)+1)'(v[i]);
  end
  assign ready = cnt <= ($clog2(N)+1)'(N - NENQ);

  always_ff @(posedge clk) begin
    logic [N-1:0] nv;
    nv = v;
    for (int p = 0; p < NP; p++) nv &= ~sel[p];
    for (int i = 0; i < N; i++) begin
      if (b1[i]) r1[i] <= 0;
      if (b2[i]) r2[i] <= 0;
      if (b3[i]) r3[i] <= 0;
      for (int w = 0; w < NLD; w++) if (sp_v[w]) begin
        if (sp_p[w] == q[i].ps1) r1[i] <= 1;
        if (sp_p[w] == q[i].ps2) r2[i] <= 1;
        if (sp_p[w] == q[i].ps3) r3[i] <= 1;
      end
      for (int w = 0; w < NW; w++) if (wk_v[w]) begin
        if (wk_p[w] == q[i].ps1) r1[i] <= 1;
        if (wk_p[w] == q[i].ps2) r2[i] <= 1;
        if (wk_p[w] == q[i].ps3) r3[i] <= 1;
      end
      if (kill.valid && younger(q[i].rob, kill.rob)) nv[i] = 0;
    end
    if (rst || flush_all) nv = '0;
    else begin
      logic [N-1:0] free;
      free = ~v;                            // entries leaving this cycle are reused from the next one
      for (int e = 0; e < NENQ; e++)
        if (enq_v[e]) begin
          for (int i = 0; i < N; i++)
            if (free[i]) begin
              q[i] <= enq[e]; r1[i] <= enq_r1[e]; r2[i] <= enq_r2[e]; r3[i] <= enq_r3[e]; ports[i] <= enq_ports[e];
              older[i] <= nv;
              for (int j = 0; j < N; j++) if (j != i) older[j][i] <= 0;
              nv[i] = 1; free[i] = 0;
              break;
            end
        end
    end
    v <= nv;
  end
endmodule

// one small queue per port instead of one large queue: each selects a single instruction, so no port waits for another's choice
module iq_split import ooo_pkg::*; #(parameter int N = 16, NENQ = DW, NP = 4, NW = 9) (
  input  logic                    clk, rst,
  input  logic                    flush_all,
  input  redir_kill_t             kill,
  input  logic [NENQ-1:0]         want,                 // instructions that would enter, whether or not dispatch proceeds
  input  logic [NENQ-1:0]         enq_v,
  input  uop_t [NENQ-1:0]         enq,
  input  logic [NENQ-1:0]         enq_r1, enq_r2, enq_r3,
  input  logic [NENQ-1:0][NP-1:0] enq_ports,
  output logic                    ready,
  input  logic [NW-1:0]           wk_v,
  input  preg_t [NW-1:0]          wk_p,
  input  logic [NLD-1:0]          sp_v, sp_bad,
  input  preg_t [NLD-1:0]         sp_p, sp_bp,
  input  logic [NP-1:0]           port_ok,
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  logic [NP-1:0][NENQ-1:0]    ev;
  logic [NP-1:0][$clog2(N):0] cnt;
  // steering: the least occupied queue that can execute it; dispatch waits only if an instruction has no room
  always_comb begin
    logic [NP-1:0][$clog2(N)+1:0] c;
    ev = '0; ready = 1;
    for (int p = 0; p < NP; p++) c[p] = ($clog2(N)+2)'(cnt[p]);
    for (int e = 0; e < NENQ; e++) if (want[e]) begin
      int b;
      b = -1;
      for (int p = 0; p < NP; p++) if (enq_ports[e][p] && (b < 0 || c[p] < c[b])) b = p;
      if (b >= 0) begin
        if (c[b] >= ($clog2(N)+2)'(N)) ready = 0;
        ev[b][e] = 1; c[b] = c[b] + 1;
      end
    end
  end
  for (genvar p = 0; p < NP; p++) begin : q
    iq #(.N(N), .NENQ(NENQ), .NP(1), .NW(NW)) u(.clk, .rst, .flush_all, .kill, .enq_v(ev[p] & enq_v), .enq, .enq_r1, .enq_r2, .enq_r3, .enq_ports('1),
      .ready(), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(port_ok[p]), .iss_v(iss_v[p]), .iss(iss[p]));
    assign cnt[p] = u.cnt;
  end
endmodule
