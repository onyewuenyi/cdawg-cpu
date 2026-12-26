// ittage.sv - targets of indirect jumps, chosen by the path that led to them: two tagged tables, longer history first
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module ittage import ooo_pkg::*; (
  input  logic        clk, rst,
  input  logic [63:0] pc,                      // block to be fetched in the next cycle
  input  hist_t       hist,
  output logic        hit,
  output logic [47:0] tgt,
  input  logic [63:0] pc2,                     // and the block after it
  input  hist_t       hist2,
  output logic        hit2,
  output logic [47:0] tgt2,
  input  logic        uv, umisp,
  input  logic [63:0] upc,
  input  hist_t       uhist,
  input  logic [47:0] utgt
);
  localparam int IDX = 9, TAG = 9;
  typedef struct packed {logic v; logic [TAG-1:0] tag; logic [1:0] conf; logic [47:0] tgt;} ent_t;
  function automatic logic [17:0] key(input logic [63:0] p, input hist_t h, input int len);   // {tag, index}
    hist_t m; logic [17:0] f;
    m = h & ((HL'(1) << len) - HL'(1)); f = '0;
    for (int i = 0; i < len; i += 17) f ^= 18'(17'(m >> i));
    return f ^ (f << 5) ^ 18'(p[63:5]) ^ {p[13:5], 9'b0};
  endfunction
  localparam int L0 = 16, L1 = 64;
  ent_t t0 [1 << IDX], t1 [1 << IDX];
  logic [17:0] k0, k1, u0, u1;
  ent_t e0, e1, x0, x1;
  always_ff @(posedge clk) begin k0 <= key(pc, hist, L0); k1 <= key(pc, hist, L1); end
  assign u0 = key(upc, uhist, L0); assign u1 = key(upc, uhist, L1);
  assign e0 = t0[k0[IDX-1:0]]; assign e1 = t1[k1[IDX-1:0]];
  assign x0 = t0[u0[IDX-1:0]]; assign x1 = t1[u1[IDX-1:0]];
  wire h0 = e0.v && e0.tag == k0[17:9], h1 = e1.v && e1.tag == k1[17:9];
  wire y0 = x0.v && x0.tag == u0[17:9], y1 = x1.v && x1.tag == u1[17:9];
  assign hit = h0 | h1;
  assign tgt = h1 ? e1.tgt : e0.tgt;
  if (NXL != 0) begin : two
    logic [17:0] j0, j1; ent_t d0, d1;
    always_ff @(posedge clk) begin j0 <= key(pc2, hist2, L0); j1 <= key(pc2, hist2, L1); end
    assign d0 = t0[j0[IDX-1:0]]; assign d1 = t1[j1[IDX-1:0]];
    wire g0 = d0.v && d0.tag == j0[17:9], g1 = d1.v && d1.tag == j1[17:9];
    assign hit2 = g0 | g1; assign tgt2 = g1 ? d1.tgt : d0.tgt;
  end else begin : one
    assign hit2 = 0; assign tgt2 = '0;
  end
  function automatic ent_t learn(input ent_t e, input logic [47:0] g);
    learn = e;
    if (e.tgt == g) begin if (e.conf != 3) learn.conf = e.conf + 1; end
    else if (e.conf != 0) learn.conf = e.conf - 1;
    else learn.tgt = g;
  endfunction
  always_ff @(posedge clk)
    if (rst) for (int i = 0; i < (1 << IDX); i++) begin t0[i].v <= 0; t1[i].v <= 0; end
    else if (uv) begin
      if (y1) t1[u1[IDX-1:0]] <= learn(x1, utgt);
      else if (y0) t0[u0[IDX-1:0]] <= learn(x0, utgt);
      // A miss claims an entry in both tables, unless the short one had the jump: that entry is then wrong, and more history is
      // wanted.  Claiming the short one first and the long one only after a hit there left the long one unused when two places
      // of a program took turns in one entry of the short one: neither ever hit.
      if (umisp && !y1) begin
        if (!x1.v || x1.conf == 0) t1[u1[IDX-1:0]] <= '{1'b1, u1[17:9], 2'd0, utgt}; else t1[u1[IDX-1:0]].conf <= x1.conf - 1;
        if (!y0) begin
          if (!x0.v || x0.conf == 0) t0[u0[IDX-1:0]] <= '{1'b1, u0[17:9], 2'd0, utgt}; else t0[u0[IDX-1:0]].conf <= x0.conf - 1;
        end
      end
    end
endmodule
