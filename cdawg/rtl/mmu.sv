// mmu.sv - address translation: fully associative first-level TLB, and a page walker with a 2048-entry second level
// Sv39, Sv48 and Sv57 with Svnapot and Svpbmt, and for guests the second stage (Sv39x4, Sv48x4, Sv57x4).
// An entry maps a guest virtual page straight to a physical one: the smaller of the two stages' pages, with both permissions.
// A page fault that reaches the head of the reorder buffer is walked again there, when no older store is waiting.  That walk
// decides: the access is fine by now, or it needs accessed/dirty bits, which are then written (Svadu), or it is a real fault,
// and of which stage.  So the bits are never set by an instruction that does not complete.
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
  output logic  [NP-1:0]     nc               // uncached page
);
  tlbe_t               e [N];
  logic [$clog2(N)-1:0] wp;
  always_comb
    for (int p = 0; p < NP; p++) begin
      hit[p] = 1; pf[p] = 0; pa[p] = va[p]; nc[p] = 0;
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
            nc[p] = m.nc;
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

// Several walks take turns in one datapath, a step each: walk 0 is for fetch and for the instruction at the head, the others for data.
// A walk whose page-table entry is not in the cache has its miss started and is asked again in its next turn.
module ptw import ooo_pkg::*; (
  input  logic         clk, rst,
  input  tlbf_t        flush,
  input  logic         kill,                  // drop the walk in progress: a root register is changing
  input  pmpcfg_t      pmpcfg,
  input  pmpaddr_t     pmpaddr,
  input  logic         ireq_v, dreq_v,
  input  xlen_t        ireq_va, dreq_va,
  input  vctx_t        ireq_ctx, dreq_ctx,
  input  logic         rv,                    // walk for the instruction at the head; held until rdone
  input  xlen_t        rva,
  input  logic [1:0]   racc,
  input  vctx_t        rctx,
  output logic         rdone,
  output logic [1:0]   rres,                  // 0 try the access again, 1 page fault, 2 access fault, 3 guest page fault
  output xlen_t        rgpa,                  // guest physical address that faulted
  output logic [1:0]   rimp,                  // it was a guest page-table entry being 1 read, 2 written
  input  logic [1:0]   dreq_id,               // a data walk that is free
  input  logic         dreq_ns,
  output logic [NDW-1:0] dbusy, dns,          // drops in the cycle after the fill; the walk is for the access at the head
  output logic [NDW-1:0][46:0] dvpn,
  output logic         ifill, dfill,
  output tlbe_t        fill,
  output logic         m_v,                   // read of one PTE through the L1 data cache
  output xlen_t        m_pa,
  output logic         m_we,                  // write accessed/dirty bits instead
  output xlen_t        m_wd,
  input  logic         m_ack,
  input  xlen_t        m_d
);
  // P_PTE reads an entry of the first stage, P_PU updates it; P_G and P_GU do the same in the second stage
  typedef enum logic [2:0] {P_IDLE, P_L2, P_PTE, P_PU, P_G, P_GU, P_FIN} pst_t;
  typedef enum logic [1:0] {G_RD, G_WR, G_FIN} gfor_t;                        // what the second stage translates: a PTE read, a PTE write, the access
  typedef struct packed {
    pst_t st; gfor_t gfor; logic isr, ns;       // isr: for the head
    vctx_t c; xlen_t va, upd, gupd, gpa, ppa;   // upd, gupd: updated entry of each stage, as one can wait for the other; ppa: physical address of the first-stage entry
    logic [2:0] lvl, glvl; logic [43:0] gbase;
    logic gl;                                   // a global non-leaf entry was passed
    tlbe_t f;                                   // entry being built
    logic [1:0] res;
  } walk_t;
  localparam int NW = NDW + 1;
  walk_t       w [NW];
  walk_t       q;                               // the walk whose turn it is
  logic [2:0]  s, last;
  always_comb begin
    s = last;
    for (int k = NW; k > 0; k--) begin
      logic [3:0] j; j = 4'(last) + 4'(k); if (j >= 4'(NW)) j = j - 4'(NW);
      if (w[j[2:0]].st != P_IDLE) s = j[2:0];
    end
    q = w[s];
    for (int k = 0; k < NDW; k++) begin dbusy[k] = w[k+1].st != P_IDLE; dns[k] = w[k+1].ns; dvpn[k] = w[k+1].va[58:12]; end
  end
  always_ff @(posedge clk) last <= rst ? '0 : s;
  wire         isd = s != 0, isr = q.isr;
  wire pst_t   st = q.st;
  wire gfor_t  gfor = q.gfor;
  wire vctx_t  c = q.c;
  wire xlen_t  va = q.va, gpa = q.gpa;
  wire tlbe_t  f = q.f;
  wire [2:0]   lvl = q.lvl, glvl = q.glvl;
  wire [1:0]   acc = racc;
  wire [46:0]  vpn = va[58:12];
  // second level: 512 sets, 4 ways, 4 KiB pages
  tlbe_t       l2 [512][4];
  logic [3:0]  l2v [512];
  logic [1:0]  l2r;
  logic        l2hit;
  tlbe_t       l2e;
  always_comb begin
    l2hit = 0; l2e = '0;
    for (int w = 0; w < 4; w++)
      if (l2v[vpn[8:0]][w] && l2[vpn[8:0]][w].vpn == vpn && l2[vpn[8:0]][w].virt == c.v && l2[vpn[8:0]][w].vmid == c.vmid
          && (l2[vpn[8:0]][w].g || l2[vpn[8:0]][w].asid == c.asid)) begin l2hit = 1; l2e = l2[vpn[8:0]][w]; end
  end

  function automatic xlen_t pteadr(input logic [43:0] b, input logic [2:0] l, input logic [46:0] v);
    return {8'b0, b, 9'(v >> (6'(l) * 6'd9)), 3'b0};
  endfunction
  // the root of the second stage is four pages long
  wire         groot = glvl == 3'd2 + 3'(c.gmode);
  wire [10:0]  gidx  = 11'(gpa[58:12] >> (6'(glvl) * 6'd9));
  wire xlen_t  g_pa  = groot ? {8'b0, q.gbase[43:2], gidx, 3'b0} : {8'b0, q.gbase, gidx[8:0], 3'b0};
  wire         ing   = st == P_G || st == P_GU;
  assign m_pa = ing ? g_pa : q.ppa;
  assign m_we = st == P_PU || st == P_GU;
  wire         bad   = !is_ram(m_pa) || !pmp_ok(m_pa, 2'd1, m_we ? 2'd1 : 2'd0, pmpcfg, pmpaddr);
  // first-stage entries can name guest physical addresses that the second stage is too narrow for
  wire         wide  = st == P_G && (c.gmode == 2'd0 ? gpa[63:41] != 0 : c.gmode == 2'd1 ? gpa[63:50] != 0 : gpa[63:59] != 0);
  assign m_v  = (st inside {P_PTE, P_G} || m_we) && !bad && !wide;
  assign m_wd = ing ? q.gupd : q.upd;
  // the entry just read
  wire         pbe    = ing ? c.gpbmte : c.pbmte;
  wire [2:0]   lv     = ing ? glvl : lvl;
  wire         leaf   = m_d[1] || m_d[3];
  wire         inval  = !m_d[0] || (!m_d[1] && m_d[2]) || m_d[60:54] != 0 || (m_d[62:61] != 0 && !pbe) || m_d[62:61] == 2'd3
                        || (leaf ? (m_d[53:10] & 44'(vmask(lv, 1'b0))) != 0 || (m_d[63] && (lv != 0 || m_d[13:10] != 4'b1000))
                                 : lv == 0 || m_d[63] || m_d[62:61] != 0 || m_d[7] || m_d[6] || m_d[4]);
  wire [43:0]  pmsk   = 44'(vmask(lv, m_d[63]));
  wire [43:0]  lppn   = (m_d[53:10] & ~pmsk) | ((ing ? gpa[55:12] : va[55:12]) & pmsk);        // the 4 KiB page wanted
  // permission checks of the walk at the head, apart from the accessed and dirty bits
  wire         rperm  = (acc == 2'd0 ? m_d[1] || (c.mxr && m_d[3]) : acc == 2'd1 ? m_d[2] : m_d[3])
                        && (c.prv == 2'd0 ? m_d[4] : !m_d[4] || (acc != 2'd2 && c.sum));
  wire         gperm  = m_d[4] && (gfor == G_RD ? m_d[1] : gfor == G_WR ? m_d[2] : acc == 2'd0 ? m_d[1] || (c.gmxr && m_d[3]) : acc == 2'd1 ? m_d[2] : m_d[3]);
  wire         wrd    = ing && gfor != G_FIN ? gfor == G_WR : acc == 2'd1;                      // needs the dirty bit
  wire         adn    = !m_d[6] || (wrd && !m_d[7]);
  // merging the sizes: twice the level, plus one for a 64 KiB range
  wire [3:0]   szv    = c.vs ? {f.lvl, f.nap} : 4'd15;
  wire [3:0]   szg    = {glvl, m_d[63]};
  wire [3:0]   szm    = szv < szg ? szv : szg;

  assign fill  = st == P_L2 ? l2e : f;
  wire   done  = (st == P_L2 && l2hit) || st == P_FIN;
  assign ifill = done && !isr && !isd && !flush.v && !kill;
  assign dfill = done && !isr && isd && !flush.v && !kill;
  assign rdone = st == P_FIN && isr;
  assign rres  = q.res;
  assign rgpa  = gpa;
  assign rimp  = q.res != 2'd3 || gfor == G_FIN ? 2'd0 : gfor == G_RD ? 2'd1 : 2'd2;

  task automatic start_g(inout walk_t n, input gfor_t x, input xlen_t a);
    n.st = P_G; n.gfor = x; n.gpa = a; n.gbase = c.groot; n.glvl = 3'd2 + 3'(c.gmode);
  endtask
  task automatic fail(inout walk_t n, input logic [1:0] why);
    n.st = P_FIN; n.res = why; n.f.flt = 1; n.f.lvl = 0; n.f.nap = 0; n.f.g = 0; n.f.frag = 0;
  endtask
  function automatic walk_t start(input xlen_t a, input vctx_t x, input logic head, ns);
    start = '0; start.c = x; start.va = a; start.st = P_L2; start.isr = head; start.ns = ns;
  endfunction

  always_ff @(posedge clk)
    if (rst || flush.v || kill) begin
      for (int k = 0; k < NW; k++) w[k].st <= P_IDLE;
      if (rst) l2r <= 0;
      // by page: one set.  By address space alone: everything, as finding the entries would take a sweep
      if (rst || (flush.v && !flush.va_v)) for (int i = 0; i < 512; i++) l2v[i] <= '0;
      else if (flush.v) l2v[flush.vpn[8:0]] <= '0;
    end else begin
      walk_t n;
      n = q;
      case (st)
        P_L2:   if (l2hit && !isr) n.st = P_IDLE;
                else begin
                  n.f = '0; n.f.v = 1; n.f.vpn = vpn; n.f.asid = c.asid; n.f.virt = c.v; n.f.vmid = c.vmid; {n.f.gr, n.f.gw, n.f.gx} = 3'b111;
                  n.gl = 0; n.res = 0; n.gfor = G_FIN; n.gpa = va; n.lvl = 3'd2 + 3'(c.mode);
                  if (!c.on) n.st = P_FIN;
                  else if (!va_ok(va, c)) begin n.st = P_FIN; n.res = c.vs ? 2'd1 : 2'd3; n.f.flt = 1; end
                  else if (!c.vs) begin {n.f.r, n.f.w, n.f.x, n.f.a, n.f.d} = '1; n.f.lvl = 3'd7; start_g(n, G_FIN, va); end
                  else begin
                    n.ppa = pteadr(c.root, 3'd2 + 3'(c.mode), vpn); n.st = P_PTE;
                    if (c.gs) start_g(n, G_RD, pteadr(c.root, 3'd2 + 3'(c.mode), vpn));
                  end
                end
        P_PTE:  if (bad) fail(n, 2'd2);
                else if (m_ack) begin
                  if (inval) fail(n, 2'd1);
                  else if (!leaf) begin
                    n.gl = q.gl | m_d[5]; n.lvl = lvl - 1; n.ppa = pteadr(m_d[53:10], lvl - 3'd1, vpn);
                    if (c.gs) start_g(n, G_RD, pteadr(m_d[53:10], lvl - 3'd1, vpn));
                  end else if (isr && (!rperm || (adn && !c.adue))) fail(n, 2'd1);
                  else if (isr && adn) begin
                    n.upd = m_d | 64'h40 | (wrd ? 64'h80 : 64'h0); n.st = P_PU;
                    if (c.gs) start_g(n, G_WR, gpa);
                  end else begin
                    n.f.ppn = lppn; n.f.lvl = lvl; n.f.nap = m_d[63]; n.f.nc = m_d[62:61] != 0; n.f.g = m_d[5] | q.gl;
                    {n.f.d, n.f.a, n.f.u, n.f.x, n.f.w, n.f.r} = {m_d[7], m_d[6], m_d[4], m_d[3], m_d[2], m_d[1]};
                    n.st = P_FIN;
                    if (c.gs) start_g(n, G_FIN, {8'b0, lppn, va[11:0]});
                  end
                end
        P_PU:   if (bad) fail(n, 2'd2); else if (m_ack) n.st = P_PTE;             // then read it again
        P_G:    if (wide) fail(n, 2'd3);
                else if (bad) fail(n, 2'd2);
                else if (m_ack) begin
                  if (inval) fail(n, 2'd3);
                  else if (!leaf) begin n.glvl = glvl - 1; n.gbase = m_d[53:10]; end
                  else if ((isr || gfor != G_FIN) && (!gperm || (adn && !(isr && c.gadue)))) fail(n, 2'd3);
                  else if (isr && adn) begin n.gupd = m_d | 64'h40 | (wrd ? 64'h80 : 64'h0); n.st = P_GU; end
                  else if (gfor != G_FIN) begin
                    n.ppa = {8'b0, lppn, gpa[11:0]}; n.st = gfor == G_WR ? P_PU : P_PTE;
                  end else begin
                    n.f.ppn = lppn; {n.f.lvl, n.f.nap} = szm; n.f.frag = c.vs && szv > szg; n.f.nc = f.nc || m_d[62:61] != 0;
                    n.f.gr = m_d[1] && m_d[4] && m_d[6]; n.f.gx = m_d[3] && m_d[4] && m_d[6]; n.f.gw = m_d[2] && m_d[4] && m_d[6] && m_d[7];
                    n.st = P_FIN;
                  end
                end
        P_GU:   if (bad) fail(n, 2'd2); else if (m_ack) n.st = P_G;
        default: n.st = P_IDLE;
      endcase
      if (st != P_IDLE) w[s] <= n;
      if (w[0].st == P_IDLE) begin
        if (rv) w[0] <= start(rva, rctx, 1'b1, 1'b0); else if (ireq_v) w[0] <= start(ireq_va, ireq_ctx, 1'b0, 1'b0);
      end
      if (dreq_v) w[3'(dreq_id) + 3'd1] <= start(dreq_va, dreq_ctx, 1'b0, dreq_ns);
      if (st == P_FIN && !isr && !f.flt && c.on && f.lvl == 0 && !f.nap && !f.frag && f.a && (f.d || !f.w)) begin
        l2[vpn[8:0]][l2r] <= f; l2v[vpn[8:0]][l2r] <= 1; l2r <= l2r + 1;
      end
    end
endmodule
