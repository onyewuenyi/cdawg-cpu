// stride_prefetch.sv - L1D prefetcher: a table indexed by the load's PC learns how far one execution of a load is from the last,
// and asks for the lines of the next ones.  Each load is kept as far ahead as it takes for it to find its line.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module stride_prefetch import ooo_pkg::*; (
  input  logic                 clk, rst, nopf,      // nopf: learn, but ask for nothing
  input  logic  [NLD-1:0]      v, miss,             // loads that run for the first time; the line is not here yet
  input  xlen_t [NLD-1:0]      pc, pa,
  input  logic  [NLD-1:0][2:0] vk,                  // piece of a vector load, 16 bytes each
  input  logic  [NLD-1:0][1:0] span,                // the region around pa that is mapped as one (see same_span)
  output logic                 pf_v,                // line to ask for; it stays until it is taken
  output logic  [57:0]         pf_line,
  output logic  [1:0]          pf_span,
  input  logic                 pf_go, pf_hit        // taken; it was in the cache already
);
  localparam int KM = 16, NQ = 8;                   // most steps ahead; requests that wait
  // The pieces of a vector load share a PC, and the pipes run them, and the executions of one load, in any order.  So a load is
  // trained once per execution, with the address of its first piece, and an execution that comes a few steps early or late is no
  // surprise.  (Taken for a jump it would make the load ask for its lines again, find them there, and stay less far ahead: then
  // loads wait, and run in still less order.)
  typedef struct packed {
    logic [8:0] tag; logic [47:0] last; logic signed [15:0] step; logic [1:0] conf;
    logic [4:0] k, kt;                              // steps asked for beyond last; steps to stay ahead
    logic [2:0] vm;                                 // its last piece
  } pf_t;
  typedef struct packed {logic [47:0] a; logic signed [15:0] step; logic [4:0] k; logic [2:0] n, vm; logic [1:0] span; logic [7:0] x;} rq_t;
  typedef struct packed {logic [47:0] a, t; logic signed [15:0] step; logic [2:0] n, vm; logic [1:0] span; logic [7:0] x;} it_t;
  pf_t                  tab [256];
  // ---- the loads of the last cycle
  logic [NLD-1:0]       rv, rm;
  logic [NLD-1:0][7:0]  rx;
  logic [NLD-1:0][8:0]  rt;
  logic [NLD-1:0][47:0] ra;
  logic [NLD-1:0][2:0]  rk;
  logic [NLD-1:0][1:0]  rs;
  always_ff @(posedge clk) begin
    rv <= rst ? '0 : v; rm <= miss; rk <= vk; rs <= span;
    for (int p = 0; p < NLD; p++) begin
      rx[p] <= pc[p][9:2] ^ {pc[p][1], 7'b0}; rt[p] <= {pc[p][1], pc[p][17:10]}; ra[p] <= pa[p][47:0] - 48'({vk[p], 4'b0});
    end
  end
  // ---- learn, and decide what to ask for: one request a cycle, for up to two steps or four lines
  pf_t  [NLD-1:0] ne;
  logic           qv, room;
  rq_t            q;
  always_comb begin
    qv = 0; q = '0; ne = '0;
    for (int p = 0; p < NLD; p++) begin
      pf_t e; logic signed [47:0] d; logic [47:0] m; logic [3:0] mv; logic lines, ev, near, late; logic [4:0] w; logic [15:0] as;
      e = tab[rx[p]];
      for (int j = 0; j < p; j++) if (rv[j] && rx[j] == rx[p]) e = ne[j];
      d = $signed(ra[p] - e.last); ev = 0; mv = '0;
      as = e.step < 0 ? 16'(-e.step) : 16'(e.step);
      lines = as < 16'd64 || as <= (16'(e.vm) + 16'd1) << 4;                   // it reads line after line
      // once the step is known: up to 7 lines or 4 steps further than the last, or as much behind it
      m = e.step < 0 ? 48'(e.last[47:6]) - 48'(ra[p][47:6]) : 48'(ra[p][47:6]) - 48'(e.last[47:6]);
      near = 0; late = 0;
      if (e.conf >= 2) begin
        if (lines) begin near = d[47] == e.step[15] && m < 48'd8; late = d[47] != e.step[15] && -m < 48'd8; end
        else for (int n = 1; n < 5; n++) begin if (d == 48'(e.step) * n) begin near = 1; m = 48'(n); end if (d == -(48'(e.step) * n)) late = 1; end
      end
      if (e.tag != rt[p]) e = '{rt[p], ra[p], 16'sd0, 2'd0, 5'd0, 5'd0, rk[p]};
      else if (d == 0) begin if (rk[p] > e.vm) e.vm = rk[p]; end
      else if (late) ;
      else begin
        if (d == 48'(e.step) || near) begin
          if (d == 48'(e.step) && e.conf != 3) e.conf = e.conf + 1;
          mv = lines || near ? m[3:0] : 4'd1;
          e.k = e.k > 5'(mv) ? e.k - 5'(mv) : 5'd0;
          if (!same_span({16'b0, ra[p][47:6]}, {16'b0, e.last[47:6]}, rs[p])) e.k = '0;
          ev = mv != 0;
        end else begin
          if (e.conf >= 2) e.conf = e.conf - 1;                                // a jump: from there it goes on as before
          else begin e.step = d > 32767 || d < -32768 ? 16'sd0 : d[15:0]; e.conf = '0; e.kt = '0; end
          e.k = '0;
        end
        e.last = ra[p];
      end
      if (ev && rm[p] && e.conf >= 2 && e.kt < 5'(KM)) e.kt = e.kt + 1;        // it came too late, or not at all
      w = e.kt > e.k ? e.kt - e.k : 5'd0;
      if (rv[p] && e.conf >= 2 && e.step != 0 && w != 0 && !qv && room && !nopf) begin
        qv = 1;
        q = '{ra[p], lines ? (e.step < 0 ? -16'sd64 : 16'sd64) : e.step, e.k, w > (lines ? 5'd4 : 5'd2) ? (lines ? 3'd4 : 3'd2) : w[2:0], lines ? 3'd0 : e.vm, rs[p], rx[p]};
        e.k = e.k + 5'(q.n);
      end
      ne[p] = e;
    end
  end
  // ---- where they are, then one line a cycle
  rq_t         s;
  logic        sv, hv;
  it_t         fq [NQ], h;
  logic [3:0]  fw, fr;
  logic [1:0]  j;                                   // line of a step
  logic        fbv;
  logic [7:0]  fbx;
  wire [47:0]  s_t  = 48'(s.a + 48'(s.step) * 48'(s.k + 5'd1));
  wire [7:0]   h_l  = 8'(h.t[5:0]) + {1'b0, h.vm, 4'b0};      // its last piece starts in line h_l[7:6] of the step
  wire [47:0]  h_n  = h.t + 48'(h.step);
  assign room    = 4'(fw - fr) < 4'(NQ - 2);
  assign pf_line = {16'b0, h.t[47:6]} + 58'(j);
  assign pf_span = h.span;
  wire   h_in    = same_span(pf_line, {16'b0, h.a[47:6]}, h.span) && is_ram({pf_line, 6'b0});
  assign pf_v    = hv && h_in;
  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < 256; i++) tab[i] <= '0;
      sv <= 0; hv <= 0; fw <= 0; fr <= 0; fbv <= 0; j <= 0;
    end else begin
      for (int p = 0; p < NLD; p++) if (rv[p]) tab[rx[p]] <= ne[p];
      // the line was here already: this load can do with less
      fbv <= pf_v && pf_go && pf_hit; fbx <= h.x;
      if (fbv && tab[fbx].kt != 0) begin
        logic b;
        b = 0;
        for (int p = 0; p < NLD; p++) if (rv[p] && rx[p] == fbx) b = 1;
        if (!b) tab[fbx].kt <= tab[fbx].kt - 1;
      end
      sv <= qv; s <= q;
      if (sv) begin fq[fw[2:0]] <= '{s.a, s_t, s.step, s.n, s.vm, s.span, s.x}; fw <= fw + 1; end
      if (!hv || !h_in || (pf_go && h_l[7:6] == j && h.n == 1)) begin        // the next request
        hv <= fw != fr; h <= fq[fr[2:0]]; j <= 0;
        if (fw != fr) fr <= fr + 1;
      end else if (pf_go) begin
        if (h_l[7:6] == j) begin h.t <= h_n; h.n <= h.n - 1; j <= 0; end else j <= j + 1;
      end
    end
endmodule
