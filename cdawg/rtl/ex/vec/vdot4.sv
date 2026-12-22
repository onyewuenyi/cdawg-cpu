// vdot4.sv - sums of four products of bytes, added to c
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vdot4 (input logic sa, sb, input logic [127:0] a, b, c, output logic [127:0] y);
  always_comb
    for (int k = 0; k < 4; k++) begin
      logic signed [17:0] t; logic signed [19:0] s;
      s = '0;
      for (int j = 0; j < 4; j++) begin
        t = $signed({sa & a[32*k + 8*j + 7], a[32*k + 8*j +: 8]}) * $signed({sb & b[32*k + 8*j + 7], b[32*k + 8*j +: 8]});
        s = s + 20'(t);
      end
      y[32*k +: 32] = c[32*k +: 32] + 32'(s);
    end
endmodule
