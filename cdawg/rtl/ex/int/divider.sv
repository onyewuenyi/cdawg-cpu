// divider.sv - iterative integer divider
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module divider import ooo_pkg::*; (            // 2 bits per cycle, skipping leading zeros of the dividend
  input  logic        clk, rst,
  input  logic        start, kill,
  input  logic [3:0]  op,
  input  logic        w,
  input  logic [63:0] a, b,
  output logic        busy,
  output logic        done,                    // result valid; held until ack
  input  logic        ack,
  output logic [63:0] y
);
  logic [63:0] q, d;
  logic [64:0] r;
  logic [6:0]  n;
  logic        negq, negr, rem, wq, run;
  wire sgn = !op[0];
  wire [63:0] ea = w ? {{32{sgn & a[31]}}, a[31:0]} : a;
  wire [63:0] eb = w ? {{32{sgn & b[31]}}, b[31:0]} : b;
  wire [63:0] ua = (sgn && ea[63]) ? -ea : ea;
  wire [63:0] ub = (sgn && eb[63]) ? -eb : eb;
  logic [6:0] lz;
  always_comb begin lz = 7'd64; for (int i = 0; i < 64; i++) if (ua[i]) lz = 7'd63 - 7'(i); end
  wire [6:0] skip = (ub == 0) ? 7'd0 : {lz[6:1], 1'b0};   // dividing by zero must produce all 64 ones
  assign busy = run || done;
  logic [63:0] res;
  always_comb begin
    res = rem ? (negr ? -r[63:0] : r[63:0]) : (negq ? -q : q);
    y = wq ? {{32{res[31]}}, res[31:0]} : res;
  end
  always_ff @(posedge clk)
    if (rst || kill) begin run <= 0; done <= 0; end
    else if (start) begin
      run <= 1; done <= 0; rem <= op[1]; wq <= w; d <= ub; n <= 7'd64 - skip;
      q <= ua << skip; r <= '0;
      negq <= sgn && (ea[63] ^ eb[63]) && eb != 0;        // divide by zero returns all ones, unnegated
      negr <= sgn && ea[63];
    end else if (run) begin
      if (n == 0) begin run <= 0; done <= 1; end
      else begin
        logic [64:0] t; logic [63:0] qq;
        t = r; qq = q;
        for (int k = 0; k < 2; k++) begin
          t = {t[63:0], qq[63]}; qq = {qq[62:0], 1'b0};
          if (t >= {1'b0, d}) begin t = t - {1'b0, d}; qq[0] = 1; end
        end
        r <= t; q <= qq; n <= n - 7'd2;
      end
    end else if (ack) done <= 0;
endmodule
