// iq.sv - out-of-order issue queue with an age matrix; every port issues its oldest ready candidate
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
// PAIR: two ports that take the same operations and are always ready for one
module iq import ooo_pkg::*; #(parameter int N = 32, NENQ = DW, NP = 4, NW = 9, NS = 3, NE = 1, parameter bit PAIR = 0) (
  input  logic                    clk, rst,
  input  logic                    flush_all,
  input  redir_kill_t             kill,
  input  logic [NENQ-1:0]         enq_v,
  input  uop_t [NENQ-1:0]         enq,
  input  logic [NENQ-1:0][NSRC-1:0] enq_r,              // operands already available
  input  logic [NENQ-1:0][NP-1:0] enq_ports,
  output logic                    ready,                 // room for a full group
  output logic [$clog2(N):0]      room,                  // free entries
  input  logic [NW-1:0]           wk_v,
  input  preg_t [NW-1:0]          wk_p,
  // results announced before wk would announce them: they wake only an operand that its operation takes later than the others (enq_l)
  input  logic [NE-1:0]           ew_v = '0,
  input  preg_t [NE-1:0]          ew_p = '0,
  input  logic [NENQ-1:0][NS-1:0] enq_l = '0,
  // a load about to look up the cache wakes its dependents early; if it then gives no data they are held back
  input  logic [NLD-1:0]          sp_v, sp_bad,          // sp_bad: the load woken for in the previous cycle has no data
  input  preg_t [NLD-1:0]         sp_p, sp_bp,
  input  logic [NP-1:0]           port_ok,
  input  logic                    hold = 0,              // the unit that sums vector elements is full, or the divider busy
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  uop_t         q    [N];
  logic [N-1:0] v;
  logic [NS-1:0] r [N], b [N];             // operand ready; operand was promised but did not arrive
  logic [NS-1:0] lt [N];                   // operand taken later than the others
  preg_t        t [N][NS];                 // source registers, kept apart from the rest of the entry
  function automatic preg_t src(input uop_t u, input int k);
    case (k) 0: return u.ps1; 1: return u.ps2; 2: return u.ps3; 3: return u.ps4; default: return u.ps5; endcase
  endfunction
  logic [N-1:0] older [N];                 // older[i][j]: j entered before i
  logic [NP-1:0] ports [N];
  logic [N-1:0] hr;                        // needs that unit
  logic [N-1:0] sel [NP];
  logic [N-1:0] bad;
  logic [$clog2(N):0] cnt;

  always_comb
    for (int i = 0; i < N; i++) begin
      b[i] = '0;
      if (v[i]) for (int w = 0; w < NLD; w++) if (sp_bad[w]) for (int k = 0; k < NS; k++) if (sp_bp[w] == t[i][k]) b[i][k] = 1;
      bad[i] = |b[i];
    end

  always_comb begin
    logic [N-1:0] c, taken;
    taken = '0;
    if (PAIR) begin
      // one port gets the oldest, the other the second oldest, which has exactly one older candidate.  Found at the same time: from
      // wake-up to wake-up that is 18 levels of logic for 48 entries, and 27 if the second port waits for the choice of the first
      iss = '0;
      for (int i = 0; i < N; i++) c[i] = v[i] && &r[i] && ports[i][0] && !(hold && hr[i]);
      for (int i = 0; i < N; i++) begin
        logic [N-1:0] n, o;                    // for groups of 1, 2, 4 ... entries: at least one of them is an older candidate; just one is
        n = older[i] & c; o = n;
        for (int w = 1; w < N; w = 2*w) begin o = (o & ~(n >> w)) | (~n & (o >> w)); n = n | (n >> w); end
        sel[0][i] = c[i] && !n[0]; sel[NP-1][i] = c[i] && o[0];
        for (int p = 0; p < NP; p++) if (sel[p][i]) iss[p] = q[i];
      end
      for (int p = 0; p < NP; p++) iss_v[p] = |sel[p];
    end else
      for (int p = 0; p < NP; p++) begin
        for (int i = 0; i < N; i++) c[i] = v[i] && &r[i] && ports[i][p] && !taken[i] && port_ok[p] && !(hold && hr[i]);
        iss_v[p] = |c; iss[p] = '0; sel[p] = '0;
        if (|c)
          for (int i = 0; i < N; i++)
            if (c[i] && (older[i] & c) == '0) begin sel[p][i] = 1; iss[p] = q[i]; end
        taken |= sel[p];
      end
    for (int p = 0; p < NP; p++) if (|(sel[p] & bad)) begin iss_v[p] = 0; sel[p] = '0; end       // late cancel: it stays in the queue
    cnt = '0;
    for (int i = 0; i < N; i++) cnt += ($clog2(N)+1)'(v[i]);
  end
  if (PAIR) begin : pr
    logic [NENQ-1:0] ok;
    always_comb for (int e = 0; e < NENQ; e++) ok[e] = !enq_v[e] || &enq_ports[e];
    pair_ports: assert property (@(posedge clk) disable iff (rst) &port_ok && &ok);
  end
  assign ready = cnt <= ($clog2(N)+1)'(N - NENQ);
  assign room  = ($clog2(N)+1)'(N) - cnt;

  always_ff @(posedge clk) begin
    logic [N-1:0] nv;
    nv = v;
    for (int p = 0; p < NP; p++) nv &= ~sel[p];
    for (int i = 0; i < N; i++) begin
      if (v[i]) for (int k = 0; k < NS; k++) if (!r[i][k] || b[i][k]) begin
        if (b[i][k]) r[i][k] <= 0;
        for (int w = 0; w < NLD; w++) if (sp_v[w] && sp_p[w] == t[i][k]) r[i][k] <= 1;
        for (int w = 0; w < NW; w++) if (wk_v[w] && wk_p[w] == t[i][k]) r[i][k] <= 1;
        for (int w = 0; w < NE; w++) if (ew_v[w] && lt[i][k] && ew_p[w] == t[i][k]) r[i][k] <= 1;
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
              for (int k = 0; k < NS; k++) t[i][k] <= src(enq[e], k);
              q[i] <= enq[e]; r[i] <= enq_r[e][NS-1:0]; ports[i] <= enq_ports[e]; lt[i] <= enq_l[e];
              hr[i] <= enq[e].fu == FU_DIV || (enq[e].fu == FU_V && enq[e].op == 6'(VO_FRED));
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
