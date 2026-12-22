// stride_prefetch.sv - L1D stride prefetcher, indexed by the load's PC and trained by first-time loads
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module stride_prefetch import ooo_pkg::*; (
  input  logic            clk, rst, nopf,      // nopf: train, but ask for nothing
  input  logic [NLD-1:0]  v,
  input  xlen_t [NLD-1:0] pc, pa,
  output logic            pf_v,                // line to prefetch; it is there for one cycle, taken or not
  output logic [57:0]     pf_line
);
  typedef struct packed {logic [7:0] tag; logic [47:0] last; logic signed [15:0] stride; logic [1:0] conf;} pf_t;
  pf_t          pft [256];
  logic [57:0]  pfq [8];
  logic [3:0]   pfw, pfr;
  assign pf_v = pfw != pfr;
  assign pf_line = pfq[pfr[2:0]];
  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < 256; i++) pft[i] <= '0;
      pfw <= 0; pfr <= 0;
    end else begin
      logic [3:0] w;
      w = pfw;
      for (int p = 0; p < NLD; p++)
        if (v[p]) begin
          pf_t e; logic signed [47:0] d; logic [63:0] t; logic same;
          e = pft[pc[p][8:1]];
          same = e.tag == pc[p][16:9];
          d = $signed(pa[p][47:0] - e.last);
          if (same && d == 48'(e.stride) && d != 0) begin
            if (e.conf != 3) e.conf = e.conf + 1;
            if (e.conf >= 2) begin
              // stay about four lines ahead, or eight strides when strides are longer than a line
              t = (e.stride < 64 && e.stride > -64) ? pa[p] + (e.stride > 0 ? 64'd256 : -64'd256)
                                                    : pa[p] + 64'(e.stride <<< 3);
              if (4'(w - pfr) < 4'd8 && t[63:6] != pa[p][63:6] && is_ram(t) && !nopf && t[63:12] == pa[p][63:12])
                begin pfq[w[2:0]] <= t[63:6]; w = w + 1; end
            end
          end else begin
            if (same && e.conf > 1) e.conf = e.conf - 1;
            else begin e.conf = 0; e.stride = (d > 32767 || d < -32768) ? 16'sd0 : d[15:0]; end
          end
          e.tag = pc[p][16:9]; e.last = pa[p][47:0];
          pft[pc[p][8:1]] <= e;
        end
      pfw <= w;
      if (pf_v) pfr <= pfr + 1;
    end
endmodule
