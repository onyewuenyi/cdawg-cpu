// vmuls.sv - vector integer multiplies on elements of one width
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vmuls #(parameter int E = 0) (
  input  logic         en,
  input  logic         hi, sa, sb,           // high half; operands signed
  input  logic         sub, add,             // product subtracted from, added to c
  input  logic [127:0] a, b, c,
  output logic [127:0] y
);
  localparam int W = 8 << E, N = 16 >> E;
  always_comb begin
    y = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic signed [2*W+1:0] p; logic signed [W:0] x, z; logic [W-1:0] r;
      x = {sa & a[k*W + W - 1], a[k*W +: W]}; z = {sb & b[k*W + W - 1], b[k*W +: W]}; p = x * z;
      r = hi ? p[W +: W] : p[W-1:0];
      y[k*W +: W] = sub ? c[k*W +: W] - r : add ? c[k*W +: W] + r : r;
    end
  end
endmodule
