// mem_dep_pred.sv - memory dependence predictor: loads that should wait for the address of an older store, by PC
// A collision sets the count to 3, and the load waits while it is not 0.  A wait that found a store to take data from sets it to 3 again;
// one that did not lowers it, but only in one cycle of 16: code that collides in one block of data and not in the next would
// forget in between, and a collision costs far more than a wait.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module mem_dep_pred import ooo_pkg::*; (
  input  logic                    clk, rst,
  input  xlen_t [NLD-1:0]         pc,
  output logic [NLD-1:0]          waits, wall,   // the load waits; for this store and all before it
  output logic [NLD-1:0][SQL-1:0] back,          // otherwise only for this store, counted back from the load
  input  logic [NLD-1:0]          wu_v, wu_hit,  // the load at pc has waited; there was a store to take data from
  input  logic                    wt_v,          // the load at wt_pc collided with the store at this distance
  input  xlen_t                   wt_pc,
  input  logic [SQL-1:0]          wt_dist
);
  logic [1:0]      waitcf [1024];
  logic [1023:0]   waitpc;                     // the entry is in use
  logic [1023:0]   waitall;                    // the store it collides with varies
  logic [SQL-1:0]  waitdst [1024];             // which one that is, counted back from the load; the nearest of them if it varies
  logic [15:0]     waitage;                    // everything is forgotten now and then
  always_comb for (int p = 0; p < NLD; p++) begin
    waits[p] = waitpc[pc[p][10:1]] && waitcf[pc[p][10:1]] != 0; wall[p] = waitall[pc[p][10:1]]; back[p] = waitdst[pc[p][10:1]];
  end
  always_ff @(posedge clk)
    if (rst) begin waitpc <= '0; waitage <= 0; end
    else begin
      for (int p = 0; p < NLD; p++)
        if (wu_v[p] && (wu_hit[p] || waitage[3:0] == 0)) waitcf[pc[p][10:1]] <= wu_hit[p] ? 2'd3 : waitcf[pc[p][10:1]] - 2'(waitcf[pc[p][10:1]] != 0);
      waitage <= waitage + 1;
      if (&waitage) waitpc <= '0;
      if (wt_v) begin
        logic [9:0] x;
        x = wt_pc[10:1];
        waitpc[x] <= 1; waitcf[x] <= 3; waitall[x] <= waitpc[x] && (waitall[x] || waitdst[x] != wt_dist);
        waitdst[x] <= waitpc[x] && waitdst[x] < wt_dist ? waitdst[x] : wt_dist;
      end
    end
endmodule
