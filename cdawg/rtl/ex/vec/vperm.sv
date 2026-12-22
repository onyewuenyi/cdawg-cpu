// vperm.sv - slides and gathers within one register, and reductions
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vperm #(parameter int E = 0) (
  input  logic         en,
  input  logic [2:0]   op,                   // 0 gather by vector, 1 gather by scalar, 2 slide up, 3 slide down, 4 up by one, 5 down by one
  input  logic [127:0] a, b,
  input  logic [63:0]  x,
  input  logic [7:0]   vlmax, vl,
  input  logic         ren,
  input  logic [2:0]   rop,
  input  logic [15:0]  act,
  output logic [127:0] y,
  output logic [127:0] ry
);
  localparam int W = 8 << E, N = 16 >> E, L = 4 - E;
  function automatic logic [W-1:0] ele(input logic [127:0] s, input logic [L-1:0] k); return s[k*W +: W]; endfunction
  always_comb begin
    y = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic [W-1:0] q, r;
      q = b[k*W +: W];
      case (op)
        3'd0: r = 64'(q) < 64'(vlmax) ? ele(a, q[L-1:0]) : '0;
        3'd1: r = x < 64'(vlmax) ? ele(a, x[L-1:0]) : '0;
        3'd2: r = ele(a, L'(k) - x[L-1:0]);
        3'd3: r = x < 64'(vlmax) && x[7:0] + 8'(k) < vlmax ? ele(a, L'(k) + x[L-1:0]) : '0;
        3'd4: r = k == 0 ? x[W-1:0] : ele(a, L'(k) - L'(1));
        default: r = 8'(k) + 8'd1 == vl ? x[W-1:0] : ele(a, L'(k) + L'(1));
      endcase
      y[k*W +: W] = r;
    end
  end
  always_comb begin
    logic [W-1:0] s, q;
    s = b[W-1:0]; ry = '0;
    if (ren) begin
      for (int k = 0; k < N; k++) if (act[k]) begin
        q = a[k*W +: W];
        case (rop)
          3'd0: s = s + q;
          3'd1: s = s & q;
          3'd2: s = s | q;
          3'd3: s = s ^ q;
          3'd4: s = s < q ? s : q;
          3'd5: s = $signed(s) < $signed(q) ? s : q;
          3'd6: s = s < q ? q : s;
          default: s = $signed(s) < $signed(q) ? q : s;
        endcase
      end
      ry[W-1:0] = s;
    end
  end
endmodule
