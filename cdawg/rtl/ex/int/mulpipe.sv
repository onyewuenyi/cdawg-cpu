// mulpipe.sv - 3-cycle integer multiplier
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module mulpipe import ooo_pkg::*; (           // result available in the third cycle
  input  logic        clk,
  input  logic [3:0]  op,
  input  logic        w,
  input  logic [63:0] a, b,
  output logic [63:0] y
);
  logic signed [64:0]  sa, sb;
  logic signed [129:0] p;
  logic [127:0]        c;
  logic [63:0]         r1, r2, r;
  always_comb begin
    sa = {(op == 4'(M_MULH) || op == 4'(M_MULHSU)) && a[63], a};
    sb = {(op == 4'(M_MULH)) && b[63], b};
    p  = sa * sb;
    c  = '0;
    if (op >= 4'(M_CLMUL)) for (int i = 0; i < 64; i++) if (b[i]) c ^= {64'b0, a} << i;
    case (mdop_t'(op))
      M_MUL:    r = w ? {{32{p[31]}}, p[31:0]} : p[63:0];
      M_CLMUL:  r = c[63:0];
      M_CLMULH: r = c[127:64];
      M_CLMULR: r = c[126:63];
      default:  r = p[127:64];
    endcase
  end
  always_ff @(posedge clk) begin r1 <= r; r2 <= r1; end
  assign y = r2;
endmodule
