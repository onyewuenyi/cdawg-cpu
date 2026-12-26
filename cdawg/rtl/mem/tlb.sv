// tlb.sv - fully associative first-level TLB
// Sv39, Sv48 and Sv57 with Svnapot and Svpbmt.  An entry maps a guest virtual page straight to a physical one: the smaller of the
// two stages' pages, with both permissions.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module tlb import ooo_pkg::*; #(parameter int N = 64, NP = 1) (
  input  logic               clk, rst,
  input  tlbf_t              flush,
  input  logic               flush_flt,       // forget anything that could fault, so that a retry walks again
  input  logic               fill_v,
  input  tlbe_t              fill,
  input  vctx_t [NP-1:0]     ctx,
  input  logic  [NP-1:0]     en,
  input  xlen_t [NP-1:0]     va,
  input  logic  [NP-1:0][1:0] acc,            // 0 read, 1 write, 2 execute, 3 read that needs execute permission (HLVX)
  output logic  [NP-1:0]     hit, pf,         // pf: a fault of any kind found by the walk, to be settled at the head
  output xlen_t [NP-1:0]     pa,
  output logic  [NP-1:0]     nc,              // uncached page
  output logic  [NP-1:0][1:0] span            // how large a region is mapped as one (see same_span)
);
  tlbe_t               e [N];
  if (N & (N - 1)) $fatal(1, "tlb: N must be a power of two");  // the write pointer and the read tree assume it
  logic [$clog2(N)-1:0] wp;
  always_comb
    for (int p = 0; p < NP; p++) begin
      hit[p] = 1; pf[p] = 0; pa[p] = va[p]; nc[p] = 0; span[p] = 2'd2;
      if (en[p] && ctx[p].on) begin
        tlbe_t m; logic found; logic [N-1:0] mt, lo; tlbe_t [N-1:0] t;
        m = '0; found = 0; mt = '0; lo = '0; t = '0;
        if (!va_ok(va[p], ctx[p])) pf[p] = 1;
        else begin
          for (int i = 0; i < N; i++)
            mt[i] = e[i].v && e[i].virt == ctx[p].v && e[i].vmid == ctx[p].vmid && (e[i].g || e[i].asid == ctx[p].asid)
                    && ((e[i].vpn ^ va[p][58:12]) & ~vmask(e[i].lvl, e[i].nap)) == '0;
          lo = mt;                                               // lo[i]: a match at i or below, in log2(N) steps
          for (int k = 1; k < N; k = k * 2) lo |= lo << k;
          mt &= ~(lo << 1);                                      // first match only, then an AND-OR read
          found = lo[N-1];
          for (int i = 0; i < N; i++) t[i] = e[i] & {$bits(tlbe_t){mt[i]}};
          for (int k = N/2; k > 0; k = k / 2) for (int i = 0; i < k; i++) t[i] |= t[i+k];     // balanced OR tree
          m = t[0];
          hit[p] = found;
          if (found) begin
            pa[p] = {8'b0, (m.ppn & ~44'(vmask(m.lvl, m.nap))) | (va[p][55:12] & 44'(vmask(m.lvl, m.nap))), va[p][11:0]};
            nc[p] = m.nc; span[p] = m.nap ? 2'd1 : m.lvl != 0 ? 2'd2 : 2'd0;
            pf[p] = m.flt || !m.a
              || (acc[p] == 2'd0 && !((m.r || (ctx[p].mxr && m.x)) && (m.gr || (ctx[p].gmxr && m.gx))))
              || (acc[p] == 2'd1 && !(m.w && m.d && m.gw)) || (acc[p][1] && !(m.x && m.gx))
              || (ctx[p].vs && (ctx[p].prv == 2'd0 ? !m.u : m.u && (acc[p] == 2'd2 || !ctx[p].sum)));
          end
        end
      end
    end
  always_ff @(posedge clk)
    if (rst) begin wp <= 0; for (int i = 0; i < N; i++) e[i].v <= 0; end
    else if (flush.v) begin
      for (int i = 0; i < N; i++)
        if ((!flush.va_v || e[i].frag || ((e[i].vpn ^ flush.vpn) & ~vmask(e[i].lvl, e[i].nap)) == '0) && (!flush.as_v || (!e[i].g && e[i].asid == flush.asid)))
          e[i].v <= 0;
    end
    else begin
      if (flush_flt) for (int i = 0; i < N; i++) if (e[i].flt || !e[i].a || (e[i].w && !e[i].d)) e[i].v <= 0;
      if (fill_v) begin e[wp] <= fill; wp <= wp + 1; end
    end
endmodule
