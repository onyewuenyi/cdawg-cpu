// valu.sv - vector integer operations on all elements of one width
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module valu #(parameter int E = 0) (
  input  logic               en,
  input  logic [4:0]         op,
  input  logic [127:0]       a, b,           // vs2; vs1 or scalar
  input  logic [15:0]        mk,             // mask bits of these elements
  input  logic [7:0]         base,
  output logic [127:0]       y,
  output logic [15:0]        m
);
  localparam int W = 8 << E, N = 16 >> E;
  always_comb begin
    y = '0; m = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic [W-1:0] p, q, r; logic signed [W-1:0] ps, qs; logic [E+2:0] sh; logic [7:0] c;
      p = a[k*W +: W]; q = b[k*W +: W]; ps = p; qs = q; sh = q[E+2:0]; r = p; c = '0;
      case (op)
        5'd0:  r = p + q;
        5'd1:  r = p - q;
        5'd2:  r = q - p;
        5'd3:  r = p < q ? p : q;
        5'd4:  r = ps < qs ? p : q;
        5'd5:  r = p < q ? q : p;
        5'd6:  r = ps < qs ? q : p;
        5'd7:  r = p & q;
        5'd8:  r = p | q;
        5'd9:  r = p ^ q;
        5'd10: r = p & ~q;
        5'd11: r = p << sh;
        5'd12: r = p >> sh;
        5'd13: r = ps >>> sh;
        5'd14: r = W'({p, p} >> sh);
        5'd15: r = W'(({p, p} << sh) >> W);
        5'd16: r = mk[k] ? q : p;
        5'd17: r = q;
        5'd18: r = W'(base) + W'(k);
        5'd19: for (int j = 0; j < W; j++) r[j] = p[(j / 8) * 8 + 7 - j % 8];
        5'd20: for (int j = 0; j < W / 8; j++) r[8*j +: 8] = p[W - 8 - 8*j +: 8];
        5'd21: for (int j = 0; j < W; j++) r[j] = p[W - 1 - j];
        5'd22: begin c = 8'(W); for (int j = 0; j < W; j++) if (p[j]) c = 8'(W - 1 - j); r = W'(c); end
        5'd23: begin c = 8'(W); for (int j = W - 1; j >= 0; j--) if (p[j]) c = 8'(j); r = W'(c); end
        5'd24: begin for (int j = 0; j < W; j++) c += 8'(p[j]); r = W'(c); end
        default: ;
      endcase
      y[k*W +: W] = r;
      case (op[2:0])                         // comparisons, numbered as in the instruction
        3'd0: m[k] = p == q;
        3'd1: m[k] = p != q;
        3'd2: m[k] = p < q;
        3'd3: m[k] = ps < qs;
        3'd4: m[k] = p <= q;
        3'd5: m[k] = ps <= qs;
        3'd6: m[k] = p > q;
        default: m[k] = ps > qs;
      endcase
    end
  end
endmodule
