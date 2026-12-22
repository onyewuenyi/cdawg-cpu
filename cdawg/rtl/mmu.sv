// mmu.sv - address translation: fully associative first-level TLB, and a page walker with a 2048-entry second level
// Sv39, Sv48 and Sv57 with Svnapot and Svpbmt.
// A page fault that reaches the head of the reorder buffer is walked again there, when no older store is waiting.  That walk
// decides: the access is fine by now, or it needs accessed/dirty bits, which are then written (Svadu), or it is a real fault.
// So the bits are never set by an instruction that does not complete.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module tlb import ooo_pkg::*; #(parameter int N = 64, NP = 1) (
  input  logic               clk, rst,
  input  tlbf_t              flush,
  input  logic               flush_flt,       // forget anything that could fault, so that a retry walks again
  input  logic               fill_v,
  input  tlbe_t              fill,
  input  vctx_t              ctx,
  input  logic  [NP-1:0]     en,
  input  xlen_t [NP-1:0]     va,
  input  logic  [NP-1:0][1:0] acc,            // 0 read, 1 write, 2 execute
  output logic  [NP-1:0]     hit, pf, af,     // pf page fault, af access fault during the walk
  output xlen_t [NP-1:0]     pa,
  output logic  [NP-1:0]     nc               // uncached page
);
  tlbe_t               e [N];
  logic [$clog2(N)-1:0] wp;
  always_comb
    for (int p = 0; p < NP; p++) begin
      hit[p] = 1; pf[p] = 0; af[p] = 0; pa[p] = va[p]; nc[p] = 0;
      if (en[p] && ctx.on) begin
        tlbe_t m; logic found, canon; logic [N-1:0] mt, lo; tlbe_t [N-1:0] t;
        m = '0; found = 0; mt = '0; lo = '0; t = '0;
        canon = ctx.mode == 2'd0 ? (&va[p][63:38] || !(|va[p][63:38])) : ctx.mode == 2'd1 ? (&va[p][63:47] || !(|va[p][63:47]))
                                                                       : (&va[p][63:56] || !(|va[p][63:56]));
        if (!canon) pf[p] = 1;
        else begin
          for (int i = 0; i < N; i++)
            mt[i] = e[i].v && (e[i].g || e[i].asid == ctx.asid) && ((e[i].vpn ^ va[p][56:12]) & ~vmask(e[i].lvl, e[i].nap)) == '0;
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
            af[p] = m.flt == 2'd2; nc[p] = m.nc;
            pf[p] = m.flt == 2'd1 || (m.flt == 0 && (!m.a
              || (acc[p] == 2'd0 && !(m.r || (ctx.mxr && m.x))) || (acc[p] == 2'd1 && !(m.w && m.d)) || (acc[p] == 2'd2 && !m.x)
              || (ctx.prv == 2'd0 && !m.u) || (ctx.prv != 2'd0 && m.u && (acc[p] == 2'd2 || !ctx.sum))));
          end
        end
      end
    end
  always_ff @(posedge clk)
    if (rst) begin wp <= 0; for (int i = 0; i < N; i++) e[i].v <= 0; end
    else if (flush.v) begin
      for (int i = 0; i < N; i++)
        if ((!flush.va_v || ((e[i].vpn ^ flush.vpn) & ~vmask(e[i].lvl, e[i].nap)) == '0) && (!flush.as_v || (!e[i].g && e[i].asid == flush.asid)))
          e[i].v <= 0;
    end
    else begin
      if (flush_flt) for (int i = 0; i < N; i++) if (e[i].flt != 0 || !e[i].a || (e[i].w && !e[i].d)) e[i].v <= 0;
      if (fill_v) begin e[wp] <= fill; wp <= wp + 1; end
    end
endmodule

module ptw import ooo_pkg::*; (
  input  logic         clk, rst,
  input  tlbf_t        flush,
  input  logic         kill,                  // drop the walk in progress: satp is changing
  input  logic [15:0]  asid,
  input  logic [1:0]   mode,
  input  logic [43:0]  root,
  input  pmpcfg_t      pmpcfg,
  input  pmpaddr_t     pmpaddr,
  input  logic         ireq_v, dreq_v,
  input  xlen_t        ireq_va, dreq_va,
  input  logic         pbmte,
  input  logic         rv,                    // walk for the instruction at the head; held until rdone
  input  xlen_t        rva,
  input  logic [1:0]   racc,
  input  vctx_t        rctx,
  output logic         rdone, rok, raf,       // try the access again; access fault during the walk
  output logic         ibusy, dbusy,          // drops in the cycle after the fill
  output logic         ifill, dfill,
  output tlbe_t        fill,
  output logic         m_v,                   // read of one PTE through the L1 data cache
  output xlen_t        m_pa,
  output logic         m_we,                  // write accessed/dirty bits instead
  output xlen_t        m_wd,
  input  logic         m_ack,
  input  xlen_t        m_d
);
  typedef enum logic [1:0] {P_IDLE, P_L2, P_WALK, P_UPD} pst_t;
  pst_t        st;
  logic        isd, isr;                      // walking for the data side; for the head
  xlen_t       upd;                           // the entry to write back
  logic [44:0] ivpn, dvpn, vpn;
  logic [2:0]  lvl;
  logic [43:0] base;
  logic        gl;                            // a global non-leaf entry was passed
  // second level: 512 sets, 4 ways, 4 KiB pages
  tlbe_t       l2 [512][4];
  logic [3:0]  l2v [512];
  logic [1:0]  l2r;
  logic        l2hit;
  tlbe_t       l2e;
  always_comb begin
    l2hit = 0; l2e = '0;
    for (int w = 0; w < 4; w++) if (l2v[vpn[8:0]][w] && l2[vpn[8:0]][w].vpn == vpn && (l2[vpn[8:0]][w].g || l2[vpn[8:0]][w].asid == asid)) begin l2hit = 1; l2e = l2[vpn[8:0]][w]; end
  end

  wire [8:0]  idx = 9'(vpn >> (6'(lvl) * 6'd9));
  assign m_pa = {8'b0, base, idx, 3'b0};
  wire        bad = !is_ram(m_pa) || !pmp_ok(m_pa, 2'd1, 2'd0, pmpcfg, pmpaddr);
  assign m_v  = (st == P_WALK && !bad) || m_we;
  assign m_we = st == P_UPD && pmp_ok(m_pa, 2'd1, 2'd1, pmpcfg, pmpaddr);
  assign m_wd = upd;
  // the permission check of the walk at the head, apart from the accessed and dirty bits
  wire        rperm = (racc == 2'd0 ? m_d[1] || (rctx.mxr && m_d[3]) : racc == 2'd1 ? m_d[2] : m_d[3])
                      && (rctx.prv == 2'd0 ? m_d[4] : !m_d[4] || (racc != 2'd2 && rctx.sum));
  wire        rad   = !m_d[6] || (racc == 2'd1 && !m_d[7]);
  wire        rcan  = rctx.mode == 2'd0 ? (&rva[63:38] || !(|rva[63:38])) : rctx.mode == 2'd1 ? (&rva[63:47] || !(|rva[63:47])) : (&rva[63:56] || !(|rva[63:56]));
  logic        done, next;
  always_comb begin
    logic pflt;
    fill = '{1'b1, 2'd0, vpn, m_d[53:10], lvl, m_d[62:61] != 0, m_d[63], m_d[7], m_d[6], m_d[5] | gl, m_d[4], m_d[3], m_d[2], m_d[1], asid};
    done = 0; next = 0; pflt = 0;
    if (st == P_L2 && l2hit) begin done = 1; fill = l2e; end
    if (st == P_WALK) begin
      if (bad) begin done = 1; fill.flt = 2'd2; end
      else if (m_ack) begin
        if (!m_d[0] || (!m_d[1] && m_d[2]) || m_d[60:54] != 0 || (m_d[62:61] != 0 && !pbmte) || m_d[62:61] == 2'd3) pflt = 1;
        else if (m_d[1] || m_d[3]) begin                                                      // leaf
          pflt = (m_d[53:10] & 44'(vmask(lvl, 1'b0))) != 0 || (m_d[63] && (lvl != 0 || m_d[13:10] != 4'b1000));
          done = 1;
        end else if (lvl == 0 || m_d[63] || m_d[62:61] != 0 || m_d[7] || m_d[6] || m_d[4]) pflt = 1;
        else next = 1;
        if (pflt) begin done = 1; fill.flt = 2'd1; end
      end
      if (fill.flt != 0) begin fill.lvl = 0; fill.nap = 0; fill.g = 0; end
    end
  end
  assign ifill = done && !isr && !isd && !flush.v && !kill;
  assign dfill = done && !isr && isd && !flush.v && !kill;
  always_comb begin
    rdone = 0; rok = 0; raf = 0;
    if (st == P_WALK && isr && done) begin
      rdone = 1; raf = fill.flt == 2'd2;
      if (!rcan) raf = 0;
      else if (fill.flt == 0 && rperm) begin rok = !rad; if (rad && rctx.adue) rdone = 0; end
    end
    if (st == P_UPD) begin rdone = !m_we || m_ack; rok = m_we; raf = !m_we; end
  end

  always_ff @(posedge clk)
    if (rst || flush.v || kill) begin
      st <= P_IDLE; ibusy <= 0; dbusy <= 0;
      if (rst) l2r <= 0;
      // by page: one set.  By address space alone: everything, as finding the entries would take a sweep
      if (rst || (flush.v && !flush.va_v)) for (int i = 0; i < 512; i++) l2v[i] <= '0;
      else if (flush.v) l2v[flush.vpn[8:0]] <= '0;
    end else begin
      if (ireq_v && !ibusy) begin ibusy <= 1; ivpn <= ireq_va[56:12]; end
      if (dreq_v && !dbusy) begin dbusy <= 1; dvpn <= dreq_va[56:12]; end
      case (st)
        P_IDLE: if (rv) begin st <= P_WALK; isr <= 1; vpn <= rva[56:12]; gl <= 0; base <= root; lvl <= 3'd2 + 3'(mode); end
                else if (dbusy || ibusy) begin st <= P_L2; isr <= 0; isd <= dbusy; vpn <= dbusy ? dvpn : ivpn; end
        P_L2:   if (l2hit) st <= P_IDLE;
                else begin st <= P_WALK; gl <= 0; base <= root; lvl <= 3'd2 + 3'(mode); end
        P_UPD:  if (rdone) st <= P_IDLE;
        default: if (done) begin st <= isr && !rdone ? P_UPD : P_IDLE; upd <= m_d | 64'h40 | (racc == 2'd1 ? 64'h80 : 64'h0); end else if (next) begin gl <= gl | m_d[5]; base <= m_d[53:10]; lvl <= lvl - 1; end
      endcase
      if (done && !isr) begin
        if (isd) dbusy <= 0; else ibusy <= 0;
        if (st == P_WALK && fill.flt == 0 && lvl == 0 && !fill.nap && fill.a && (fill.d || !fill.w)) begin
          l2[vpn[8:0]][l2r] <= fill; l2v[vpn[8:0]][l2r] <= 1; l2r <= l2r + 1;
        end
      end
    end
endmodule
