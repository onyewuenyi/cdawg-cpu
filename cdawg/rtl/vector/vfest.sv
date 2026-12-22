// vfest.sv - 7-bit reciprocal and reciprocal square root estimates (vfrec7, vfrsqrt7)
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vfest (
  input  logic [63:0] x,
  input  logic [2:0]  e,                     // log2 bytes: 1, 2 or 3
  input  logic        sq,                    // reciprocal square root
  input  logic [2:0]  frm,
  output logic [63:0] y,
  output logic [4:0]  fl
);
  // the specification's tables, entry 0 in the low bits
  localparam logic [895:0] RSQ = 896'h6ad9bb870e5d3b76f1ebe7efe041850e2458d1a3c8932a5cc9b3a7d0a54ea55ad5ec5ab772edfc1871e4cd9f4ead9b77f1e5d3b77f3efeff0004082040c18408143060e1c409122850b183068e1c3c81022489932854b172e60c9a3670e9e3c7d021448d2264ea14aa56b172f60c99b4;
  localparam logic [895:0] REC = 896'h0004082040c18408142860e1c408122450b163060d1c3878f2044892264ca152a58b973064c9a3670e1d3c7cfa042891a3489532750a14aa56b16ae5ec18b266d1ab66ee1cba76f1ebe7f020c28916347912a5cc9b3e851a752ad7b16adddbd830e3c99b469d7b7770e5d3af7f3efeff;
  logic        s, sub, zero, inf, nan, snan, big;
  logic [51:0] f, nf;                        // fraction, aligned to the left
  logic [10:0] ex, em, oe;
  logic signed [12:0] ne, me, bias;
  logic [5:0]  lz;
  logic [6:0]  t;
  logic [51:0] of;
  always_comb begin
    case (e)
      3'd1:    begin s = x[15]; ex = 11'(x[14:10]); f = {x[9:0], 42'b0}; em = 11'h1f; bias = 13'sd15; end
      3'd2:    begin s = x[31]; ex = 11'(x[30:23]); f = {x[22:0], 29'b0}; em = 11'hff; bias = 13'sd127; end
      default: begin s = x[63]; ex = x[62:52]; f = x[51:0]; em = 11'h7ff; bias = 13'sd1023; end
    endcase
    zero = ex == 0 && f == 0; sub = ex == 0 && f != 0; inf = ex == em && f == 0; nan = ex == em && f != 0; snan = nan && !f[51];
    lz = 0;
    for (int k = 0; k < 52; k++) if (f[k]) lz = 6'(51 - k);
    ne = sub ? -13'(lz) : 13'(ex);
    nf = sub ? f << (7'(lz) + 7'd1) : f;
    t  = sq ? RSQ[7 * {ne[0], nf[51:46]} +: 7] : REC[7 * nf[51:45] +: 7];
    me = sq ? (13'sd3 * bias - 13'sd1 - ne) >>> 1 : 13'sd2 * bias - 13'sd1 - ne;
    of = {t, 45'b0}; oe = me[10:0]; big = 0; fl = '0;
    if (!sq) begin                           // the result may be subnormal
      if (me == 0) begin of = (of >> 1) | 52'h8_0000_0000_0000; oe = 0; end
      else if (me == -13'sd1) begin of = (of >> 2) | 52'h4_0000_0000_0000; oe = 0; end
      big = sub && lz > 1;
    end
    if (nan || (sq && s && !zero)) begin
      s = 0; oe = em; of = 52'h8_0000_0000_0000; fl = (!nan || snan) ? 5'b10000 : 5'b0;
    end else if (zero) begin oe = em; of = 0; fl = 5'b01000; end
    else if (inf) begin oe = 0; of = 0; end
    else if (big) begin                      // too large: infinity or the largest finite number
      fl = 5'b00101;
      if (frm == 3'd1 || (frm == 3'd2 && !s) || (frm == 3'd3 && s)) begin oe = em - 11'd1; of = '1; end else begin oe = em; of = 0; end
    end
    case (e)
      3'd1:    y = {48'hffff_ffff_ffff, s, oe[4:0], of[51:42]};
      3'd2:    y = {32'hffff_ffff, s, oe[7:0], of[51:29]};
      default: y = {s, oe, of};
    endcase
  end
endmodule
