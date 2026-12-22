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
  input  logic [NP-1:0]           port_ok,
  output logic [NP-1:0]           iss_v,
  output uop_t [NP-1:0]           iss
);
  uop_t         q    [N];
  logic [N-1:0] v, r1, r2, r3;
  logic [N-1:0] older [N];                 // older[i][j]: j entered before i
  logic [NP-1:0] ports [N];
  logic [N-1:0] sel [NP];
  logic [$clog2(N):0] cnt;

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
