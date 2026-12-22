// vmerge.sv - merges a vector result with the old destination under the mask and vector length
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vmerge import vpipe_pkg::*; (
  input  logic         en,
  input  vctl_t        c,
  input  logic [7:0]   vl,
  input  logic [127:0] v0, old, r, m,
  output logic [127:0] y
);
  always_comb begin
    y = old;
    if (en && (vl != 0 || c.all)) begin
      if (c.md) begin
        for (int b = 0; b < 128; b++)
          if (c.ml || (8'(b) >= c.base && 8'(b) < c.base + (8'd16 >> c.ed))) begin
            if (8'(b) >= vl) y[b] = c.ta | old[b];
            else if (c.um && !v0[b]) y[b] = c.ma | old[b];
            else y[b] = m[7'(8'(b) - c.base)];
          end else if (c.one) y[b] = c.ta | old[b];
      end else
        for (int b = 0; b < 16; b++) begin
          logic [7:0] e; logic mine;
          e = c.base + 8'((c.nar ? 4'(b) & 4'd7 : 4'(b)) >> c.ed); mine = !c.nar || (b[3] == c.half);
          if (c.all) y[8*b +: 8] = r[8*b +: 8];
          else if (!mine) begin if (c.frac && c.ta) y[8*b +: 8] = '1; end
          else if (e >= vl || (c.e0 && e != 0)) begin if (c.ta) y[8*b +: 8] = '1; end
          else if (c.up && e < c.off) ;
          else if (c.um && !v0[e[6:0]]) begin if (c.ma) y[8*b +: 8] = '1; end
          else y[8*b +: 8] = r[8*b +: 8];
        end
    end
  end
endmodule
