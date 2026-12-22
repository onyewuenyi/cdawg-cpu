// dcache.sv - L1 data cache: 32 KiB, 8 way, write-back, with its write-back buffer
// Holds the tags, data and state bits.  Misses are tracked in lsu.sv, which also decides who may write.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module dcache import ooo_pkg::*; #(parameter int NLK = 1) (
  input  logic                  clk, rst,
  input  logic [NLK-1:0][57:0]  lk_line,       // tag lookups; the first NLD are loads
  output look_t [NLK-1:0]       lk,
  input  xlen_t [NLD+1:0]       rd_a,          // 16 bytes within a line, for the loads, the page walker and the atomic
  input  logic [NLD+1:0][2:0]   rd_way,
  output vreg_t [NLD+1:0]       rd_d,
  input  xlen_t                 x_a,           // 16 bytes that continue in another line
  input  logic [57:0]           x_line2,
  input  logic [2:0]            x_way, x_way2,
  output vreg_t                 x_d,
  input  logic [NLD-1:0]        lt_v,          // this load counts as a use of its line
  input  logic                  st_v,          // store, or write by the atomic
  input  xlen_t                 st_a,
  input  vreg_t                 st_d,
  input  logic [15:0]           st_bm,
  input  logic [2:0]            st_way, st_way2,
  input  logic                  st_x,          // it continues in st_line2
  input  logic [57:0]           st_line2,
  input  logic                  st_zero,       // clear the atomic's whole line
  input  logic                  pw_wr,         // page walker writes the entry it has read
  input  xlen_t                 pw_wd,
  input  logic                  cb_v, cb_drop, // cache-block operation on the atomic's line: write it back; and forget it
  input  logic                  f_v,           // line from L2
  input  logic [57:0]           f_line,
  input  logic [511:0]          f_d,
  output logic                  f_rdy, fill_go,
  output logic                  wq_empty,      // oldest line to write back
  output logic [57:0]           wq_line,
  output logic [511:0]          wq_d,
  input  logic                  wq_pop,
  output logic                  busy,          // no room for a write-back
  input  logic                  clean_v,       // write back all dirty lines
  output logic                  clean_done
);
  localparam int W = 8;
  logic [51:0]  dtag [64][W];
  logic [W-1:0] dval [64], ddir [64], dref [64];
  logic [63:0]  ddat [64*W*8];
  function automatic look_t look(input logic [57:0] l);
    look = '0;
    for (int w = 0; w < W; w++) if (dval[l[5:0]][w] && dtag[l[5:0]][w] == l[57:6]) look = '{1'b1, 3'(w)};
  endfunction
  function automatic vreg_t rdline(input xlen_t a, input logic [2:0] way);  // 16 bytes at a, within one line
    logic [191:0] d;
    d = {ddat[{a[11:6], way, a[5:3] + 3'd2}], ddat[{a[11:6], way, a[5:3] + 3'd1}], ddat[{a[11:6], way, a[5:3]}]};
    return 128'(d >> {a[2:0], 3'b0});
  endfunction
  logic [57:0]  wql [4];
  logic [511:0] wqd [4];
  logic [2:0]   wqw, wqr;
  wire          wq_full = 3'(wqw - wqr) >= 3'd4;
  assign wq_empty = wqw == wqr;
  assign wq_line = wql[wqr[1:0]];
  assign wq_d = wqd[wqr[1:0]];
  always_comb for (int k = 0; k < NLK; k++) lk[k] = look(lk_line[k]);
  always_comb for (int k = 0; k < NLD + 2; k++) rd_d[k] = rdline(rd_a[k], rd_way[k]);
  always_comb begin
    logic [191:0] d;
    for (int k = 0; k < 3; k++) begin
      logic [3:0] w;
      w = 4'(x_a[5:3]) + 4'(k);
      d[64*k +: 64] = w[3] ? ddat[{x_line2[5:0], x_way2, w[2:0]}] : ddat[{x_a[11:6], x_way, w[2:0]}];
    end
    x_d = 128'(d >> {x_a[2:0], 3'b0});
  end

  // the line a fill replaces
  wire [57:0] fl = f_line;
  logic [2:0] vic;
  logic       vic_d;
  always_comb begin
    vic = '0;
    for (int w = W-1; w >= 0; w--) if (!dref[fl[5:0]][w]) vic = 3'(w);
    for (int w = W-1; w >= 0; w--) if (!dval[fl[5:0]][w]) vic = 3'(w);
    vic_d = dval[fl[5:0]][vic] && ddir[fl[5:0]][vic];
  end
  logic cl_run;
  assign f_rdy   = (!vic_d || !wq_full) && !cl_run;
  assign fill_go = f_v && f_rdy;

  assign busy    = wq_full || cl_run;
  wire   cb_wb = cb_v && ddir[rd_a[NLD+1][11:6]][rd_way[NLD+1]];
  logic [8:0] cl_i;
  assign clean_done = cl_run && cl_i == 9'd511 && !ddir[cl_i[8:3]][cl_i[2:0]] && wq_empty;

  function automatic logic [W-1:0] touch(input logic [W-1:0] r, input logic [2:0] w);
    touch = r | (8'd1 << w);
    if (&touch) touch = 8'd1 << w;
  endfunction

  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < 64; i++) begin dval[i] <= 0; ddir[i] <= 0; dref[i] <= 0; end
      wqw <= 0; wqr <= 0; cl_run <= 0; cl_i <= 0;
    end else begin
      for (int p = 0; p < NLD; p++) if (lt_v[p] && lk[p].hit) dref[rd_a[p][11:6]] <= touch(dref[rd_a[p][11:6]], lk[p].way);
      if (st_v) begin
        logic [191:0] dd; logic [23:0] mm;
        dd = {64'b0, st_d} << {st_a[2:0], 3'b0};
        mm = {8'b0, st_bm} << st_a[2:0];
        for (int k = 0; k < 3; k++) begin                       // words 8 and up are in the second line
          logic [3:0] x;
          x = 4'(st_a[5:3]) + 4'(k);
          for (int b = 0; b < 8; b++) if (mm[8*k+b]) begin
            if (x[3]) ddat[{st_line2[5:0], st_way2, x[2:0]}][b*8 +: 8] <= dd[64*k + 8*b +: 8];
            else ddat[{st_a[11:6], st_way, x[2:0]}][b*8 +: 8] <= dd[64*k + 8*b +: 8];
          end
        end
        if (st_x) ddir[st_line2[5:0]][st_way2] <= 1;
        ddir[st_a[11:6]][st_way] <= 1;
        dref[st_a[11:6]] <= touch(dref[st_a[11:6]], st_way);
      end

      if (pw_wr) begin ddat[{rd_a[NLD][11:6], rd_way[NLD], rd_a[NLD][5:3]}] <= pw_wd; ddir[rd_a[NLD][11:6]][rd_way[NLD]] <= 1; end
      if (st_zero) begin
        for (int k = 0; k < 8; k++) ddat[{rd_a[NLD+1][11:6], rd_way[NLD+1], 3'(k)}] <= '0;
      end
      if (cb_wb) begin
        wql[wqw[1:0]] <= rd_a[NLD+1][63:6]; wqw <= wqw + 1; ddir[rd_a[NLD+1][11:6]][rd_way[NLD+1]] <= 0;
        for (int k = 0; k < 8; k++) wqd[wqw[1:0]][k*64 +: 64] <= ddat[{rd_a[NLD+1][11:6], rd_way[NLD+1], 3'(k)}];
      end
      if (cb_v && cb_drop) dval[rd_a[NLD+1][11:6]][rd_way[NLD+1]] <= 0;
      if (wq_pop) wqr <= wqr + 1;
      if (fill_go) begin
        if (vic_d) begin
          wql[wqw[1:0]] <= {dtag[fl[5:0]][vic], fl[5:0]};
          for (int k = 0; k < 8; k++) wqd[wqw[1:0]][k*64 +: 64] <= ddat[{fl[5:0], vic, 3'(k)}];
          wqw <= wqw + 1;
        end
        for (int k = 0; k < 8; k++) ddat[{fl[5:0], vic, 3'(k)}] <= f_d[k*64 +: 64];
        dtag[fl[5:0]][vic] <= fl[57:6]; dval[fl[5:0]][vic] <= 1; ddir[fl[5:0]][vic] <= 0;
        dref[fl[5:0]] <= touch(dref[fl[5:0]], vic);
      end

      // FENCE.I write-back sweep
      if (clean_v && !cl_run) begin cl_run <= 1; cl_i <= 0; end
      else if (clean_done) cl_run <= 0;
      else if (cl_run) begin
        if (ddir[cl_i[8:3]][cl_i[2:0]]) begin
          if (!wq_full) begin
            wql[wqw[1:0]] <= {dtag[cl_i[8:3]][cl_i[2:0]], cl_i[8:3]};
            for (int k = 0; k < 8; k++) wqd[wqw[1:0]][k*64 +: 64] <= ddat[{cl_i[8:3], cl_i[2:0], 3'(k)}];
            wqw <= wqw + 1; ddir[cl_i[8:3]][cl_i[2:0]] <= 0;
          end
        end else if (cl_i != 9'd511) cl_i <= cl_i + 1;
      end
    end
endmodule
