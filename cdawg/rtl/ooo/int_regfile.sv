// int_regfile.sv - physical register file for integer and floating-point values, with its bypass network
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module int_regfile import ooo_pkg::*; #(parameter int NR = 1, NB = 1, NW = 1, NA = 1) (
  input  logic            clk, rst,
  input  preg_t [NR-1:0]  rp,                  // operand reads, which also see the first NB results being written this cycle
  output xlen_t [NR-1:0]  rv,
  input  logic  [NB-1:0]  by_v,                // such a result is there, whether or not it will be written
  input  logic  [NW-1:0]  wp_v,
  input  preg_t [NW-1:0]  wp_p,
  input  xlen_t [NW-1:0]  wp_d,
  input  preg_t [NA-1:0]  ap,                  // reads at the head of the reorder buffer, without bypass
  output xlen_t [NA-1:0]  av
);
  xlen_t prf [NPR];
  always_comb
    for (int r = 0; r < NR; r++) begin
      rv[r] = prf[rp[r][PRL-1:0]];
      for (int p = 0; p < NB; p++) if (by_v[p] && wp_p[p] == rp[r]) rv[r] = wp_d[p];
      if (rp[r] == '0) rv[r] = '0;
    end
  always_comb for (int r = 0; r < NA; r++) av[r] = prf[ap[r][PRL-1:0]];
  always_ff @(posedge clk)
    if (rst) for (int i = 0; i < NPR; i++) prf[i] <= '0;
    else for (int p = 0; p < NW; p++) if (wp_v[p] && !wp_p[p][PRL]) prf[wp_p[p][PRL-1:0]] <= wp_d[p];
endmodule
