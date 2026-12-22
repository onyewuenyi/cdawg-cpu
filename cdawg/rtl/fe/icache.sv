// icache.sv - instruction cache: 32 KiB, 8 way, reads two 32-byte blocks of one page per cycle, prefetches the next two lines
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module icache import ooo_pkg::*; (
  input  logic            clk, rst,
  // lookup: the block at f2_pc and the one at f2_pc2, which is in the same page
  input  logic            f2_v, t_hit,         // t_hit: f2_pa is valid
  input  logic            f2_flt, f2_flt2,     // may not be fetched
  input  logic            f2_two,              // the second block is a branch target, not the next one in memory
  input  logic [63:0]     f2_pc, f2_pc2, f2_pa,
  output logic            ihit, ihit2,
  output logic [255:0]    iblk, iblk2,
  input  logic            inval,               // FENCE.I
  // L2
  output logic            req_v,
  output logic [63:0]     req_addr,
  output logic [1:0]      req_id,
  input  logic            req_rdy,
  input  logic            rsp_v,
  input  logic [1:0]      rsp_id,
  input  logic [511:0]    rsp_data,
  output logic            ev_icmiss
);
  localparam int IW = 8;
  logic [51:0]     itag  [64][IW];
  logic [IW-1:0]   ival  [64];
  logic [255:0]    idat  [64*IW*2];
  logic [2:0]      irep;
  logic            im_v [4], im_sent [4], im_kill [4];
  logic [57:0]     im_line [4];
  logic [2:0]      iway, iway2;
  wire  [5:0]      f2_set2 = f2_pc2[11:6];
  always_comb begin
    ihit = 0; iway = 0;
    for (int w = 0; w < IW; w++)
      if (t_hit && ival[f2_pc[11:6]][w] && itag[f2_pc[11:6]][w] == f2_pa[63:12]) begin ihit = 1; iway = 3'(w); end
    ihit2 = f2_set2 == f2_pc[11:6] && ihit && (f2_two || !f2_pc[5]); iway2 = iway;
    if (f2_set2 != f2_pc[11:6] && (f2_two || f2_set2 != 0) && !f2_flt2)
      for (int w = 0; w < IW; w++)
        if (t_hit && ival[f2_set2][w] && itag[f2_set2][w] == f2_pa[63:12]) begin ihit2 = 1; iway2 = 3'(w); end
    iblk = idat[{f2_pc[11:6], iway, f2_pc[5]}]; iblk2 = idat[{f2_set2, iway2, f2_pc2[5]}];
    if (f2_flt) begin ihit = 1; iblk = '0; end        // nothing to fetch: deliver a faulting block
  end

  function automatic logic line_present(input logic [57:0] l);
    line_present = 0;
    for (int w = 0; w < IW; w++) if (ival[l[5:0]][w] && itag[l[5:0]][w] == l[57:6]) line_present = 1;
    for (int m = 0; m < 4; m++) if (im_v[m] && !im_kill[m] && im_line[m] == l) line_present = 1;
  endfunction

  always_comb begin
    req_v = 0; req_id = 0; req_addr = 0;
    for (int m = 3; m >= 0; m--)
      if (im_v[m] && !im_sent[m]) begin req_v = 1; req_id = 2'(m); req_addr = {im_line[m], 6'b0}; end
  end
  logic [57:0] f2_line;
  assign f2_line = f2_pa[63:6];
  always_ff @(posedge clk) begin
    ev_icmiss <= 0;
    if (rst) begin
      for (int s = 0; s < 64; s++) ival[s] <= '0;
      for (int m = 0; m < 4; m++) begin im_v[m] <= 0; im_sent[m] <= 0; im_kill[m] <= 0; end
      irep <= 0;
    end else begin
      if (req_v && req_rdy) im_sent[req_id] <= 1;
      if (rsp_v) begin
        im_v[rsp_id] <= 0;
        if (!im_kill[rsp_id] && !inval) begin
          itag[im_line[rsp_id][5:0]][irep] <= im_line[rsp_id][57:6];
          ival[im_line[rsp_id][5:0]][irep] <= 1;
          idat[{im_line[rsp_id][5:0], irep, 1'b0}] <= rsp_data[255:0];
          idat[{im_line[rsp_id][5:0], irep, 1'b1}] <= rsp_data[511:256];
          irep <= irep + 1;
        end
      end
      if (inval) begin
        for (int s = 0; s < 64; s++) ival[s] <= '0;
        for (int m = 0; m < 4; m++) im_kill[m] <= 1;
      end else if (f2_v && t_hit && !f2_flt) begin
        // demand miss, or prefetch of the next two lines
        logic got;
        got = 0;
        for (int k = 0; k < 3; k++)
          if (!got && !line_present(f2_line + 58'(k)) && is_ram({f2_line + 58'(k), 6'b0}) && (k == 0 || f2_line[5:0] + 6'(k) > f2_line[5:0]))
            for (int m = 0; m < 4; m++)
              if (!got && !im_v[m] && (k == 0 || m != 0)) begin      // entry 0 is reserved for demand misses
                got = 1; im_v[m] <= 1; im_sent[m] <= 0; im_kill[m] <= 0; im_line[m] <= f2_line + 58'(k);
                if (k == 0) ev_icmiss <= 1;
              end
      end
    end
  end
endmodule
