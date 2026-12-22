// lsu.sv - load/store unit: load and store queues, non-blocking 32 KiB L1D, stride prefetcher
//   RR  operand read (back end)   AG  address add   M1  D-cache + store queue lookup, result
// Loads run ahead of older stores whose addresses are unknown.  A store that later finds a younger
// load already completed with stale data makes that load refetch at commit, and a PC-indexed table
// makes the load wait next time.  Loads that cannot complete sleep in the load queue and replay.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module lsu import ooo_pkg::*; (
  input  logic               clk, rst, nopf,
  input  logic               cf,                    // commit flush: drop everything not committed
  input  redir_kill_t        kill,
  input  robid_t             rob_head,
  // allocation at rename
  input  logic               al_go,
  input  logic [DW-1:0]      al_v,
  input  uop_t [DW-1:0]      al,
  input  sqid_t              sq_tail,
  // operand-read stage
  input  logic [NLD-1:0]     rl_v,
  input  uop_t [NLD-1:0]     rl,
  input  xlen_t [NLD-1:0]    rl_a, rl_x,           // base and index
  input  logic               rs_v,
  input  uop_t               rs,
  input  xlen_t              rs_a,
  input  logic [NLD:0][15:0] rl_bm, rl_fm,          // vector: bytes accessed; other bytes filled with ones.  [NLD] is the store
  input  logic [NLD:0][2:0]  rl_sz,
  input  logic [NLD:0]       rl_bad,
  output logic [NLD:0]       lw_v,                  // vector load done; its data follows a cycle later
  output logic [NLD:0]       vl_v,
  output preg_t [NLD:0]      vl_p, vl_o,
  output vreg_t [NLD:0]      vl_d,
  output logic [NLD:0][15:0] vl_bm, vl_fm,
  output logic [NLD:0]       mbn_v,                 // vector access that needs the serial unit: a fault, or not RAM
  output robid_t [NLD:0]     mbn_rob,
  input  logic [CW-1:0][SQL-1:0] cs_i,              // committing vector stores, for the checking model
  output xlen_t [CW-1:0]     cs_a, cs_l,
  output vreg_t [CW-1:0]     cs_d,
  output logic [CW-1:0][15:0] cs_m,
  input  logic [NSTD-1:0]    sd_v,
  input  sqid_t [NSTD-1:0]   sd_sq,
  input  vreg_t [NSTD-1:0]   sd_d,
  output logic [NLD:0]       ld_block,              // a replay takes this port; issue nothing to it
  // completion
  output logic [NLD:0]       wb_v,                  // [NLD] is the uncached path
  output logic [NLD:0]       wb_rdv,
  output preg_t [NLD:0]      wb_p,
  output xlen_t [NLD:0]      wb_d,
  output logic [NLD-1:0]     sp_v, sp_bad,          // early wake-up, and its failure one cycle later
  output preg_t [NLD-1:0]    sp_p, sp_bp,
  output robid_t [NLD:0]     wb_rob,
  output logic               sta_v,
  output robid_t             sta_rob,
  output logic [NLD:0]       lx_v,                  // address exceptions; [NLD] is the store pipe
  output robid_t [NLD:0]     lx_rob,
  output xlen_t [NLD:0]      lx_tval,
  output logic [NLD:0]       lx_pf,                 // page fault rather than access fault
  output logic [1:0]         viol_v,
  output robid_t [1:0]       viol_rob,
  // commit
  input  logic [3:0]         cm_ld, cm_st,
  output lqid_t              lq_head,
  output sqid_t              sq_head, sq_cp,
  // atomics, performed at the head of the reorder buffer
  input  logic               ns_v,
  input  sysop_t             ns_op,
  input  vctx_t              ns_ctx,                // its context: differs from ctx for hypervisor loads and stores
  input  logic               ns_hv, ns_hx, ns_mis,  // such an access; it needs execute permission; it is part of a misaligned one
  input  logic               ns_chk,                // vector access that is only checked, not performed
  input  logic [4:0]         ns_f5,
  input  logic [1:0]         ns_size,
  input  xlen_t              ns_addr, ns_wd,
  output logic               ns_done, ns_exc,
  output logic [3:0]         ns_cause,
  output xlen_t              ns_rd,
  input  logic               clean_v,               // FENCE.I: write back all dirty lines
  output logic               clean_done,
  output logic               sq_idle, io_busy,
  // uncached port
  output logic               io_v, io_we,
  output xlen_t              io_addr, io_wd,
  output logic [1:0]         io_size,
  input  logic               io_ack,
  input  xlen_t              io_rd,
  // L2
  output logic               l2_v, l2_we, l2_fl, l2_inv,
  input  logic               l2_fdone,
  input  logic [2:0]         ns_cbo,                // cache-block operation: 0 invalidate, 1 clean, 2 flush, 4 zero
  output logic [57:0]        l2_line,
  output logic [511:0]       l2_wd,
  output logic [MSL-1:0]     l2_id,
  input  logic               l2_rdy,
  input  logic               f_v,
  input  logic [MSL-1:0]     f_id,
  input  logic [511:0]       f_d,
  output logic               f_rdy,
  output logic               ev_dmiss, ev_pf, ev_fwd,
  // translation
  input  vctx_t              ctx,
  input  pmpcfg_t            pmpcfg,
  input  pmpaddr_t           pmpaddr,
  input  tlbf_t              tlb_flush,
  input  logic               tlb_fill,
  input  logic [NDW-1:0]     wks_v, wks_ns,         // page walks under way, and their pages
  input  logic [NDW-1:0][46:0] wks_vpn,
  output logic [1:0]         walk_id,
  input  tlbe_t              tlb_e,
  output logic               walk_v,
  output xlen_t              walk_va,
  output logic               walk_ns,               // the walk is for the access at the head, in its context
  input  logic               pw_v,                  // page walker reading a PTE
  input  logic               pw_we,
  input  xlen_t              pw_pa, pw_wd,
  output logic               pw_ack,
  output xlen_t              pw_d,
  // committed store leaving the queue (for the test harness)
  output logic               vs_v,                  // vector element store, for the checking model
  output xlen_t              vs_a, vs_d,
  output logic [1:0]         vs_s,
  output logic               dr_v,
  output xlen_t              dr_addr, dr_data,
  output logic [1:0]         dr_size
);
  localparam int W = 8;
  localparam logic [63:0] RAMBASE = 64'h8000_0000;
  typedef enum logic [3:0] {L_ISSQ, L_INF, L_RDY, L_SQW, L_ADW, L_MSW, L_HEAD, L_DONE, L_TLBW, L_FULL} lst_t;  // L_FULL: every miss register is taken

  // ---------------------------------------------------------------- queues
  logic         lq_v [NLQ];
  lst_t         lq_st [NLQ];
  xlen_t        lq_addr [NLQ], lq_pc [NLQ];  // the address is virtual until lq_phys
  logic [57:0]  lq_line2 [NLQ];            // second line of a crossing access
  logic         lq_phys [NLQ], lq_unc [NLQ];  // uncached: a device, or a page marked so
  logic [2:0]   lq_size [NLQ];
  logic         lq_vec [NLQ];
  logic [15:0]  lq_bm [NLQ], lq_fm [NLQ];
  preg_t        lq_old [NLQ];
  logic [1:0]   lq_uns [NLQ];                // {NaN-box, zero-extend}
  logic         lq_rdv [NLQ], lq_fwd [NLQ];
  preg_t        lq_pd [NLQ];
  robid_t       lq_rob [NLQ];
  sqid_t        lq_sqt [NLQ], lq_src [NLQ], lq_wsq [NLQ];
  logic [MSL-1:0] lq_ms [NLQ];
  logic         lq_wtd [NLQ];              // has waited for a store address
  logic         lq_wall [NLQ];             // waits for all older store addresses, not only for that of lq_wsq
  logic         lq_cov [NLQ];              // the awaited store covers the load, so its data is enough

  logic         sq_av [NSQ], sq_dv [NSQ];
  xlen_t        sq_addr [NSQ];
  vreg_t        sq_data [NSQ];
  logic [2:0]   sq_size [NSQ];
  logic         sq_vec [NSQ], sq_unc [NSQ];
  logic [15:0]  sq_bm [NSQ];               // bytes written; none for a vector store with no active element
  logic [57:0]  sq_line2 [NSQ];
  logic         sq_px [NSQ], sq_tw [NSQ];  // crosses a page; waits for a translation
  logic [2:0]   lq_wk [NLQ], sq_wk [NSQ];  // which page walk it waits for; 4: for any to be free
  robid_t       sq_rob [NSQ];

  // ---------------------------------------------------------------- L1D arrays
  logic [51:0]  dtag [64][W];
  logic [W-1:0] dval [64], ddir [64], dref [64];
  logic [63:0]  ddat [64*W*8];
  typedef struct packed {logic hit; logic [2:0] way;} look_t;
  function automatic look_t look(input logic [57:0] l);
    look = '0;
    for (int w = 0; w < W; w++) if (dval[l[5:0]][w] && dtag[l[5:0]][w] == l[57:6]) look = '{1'b1, 3'(w)};
  endfunction
  function automatic vreg_t rdline(input xlen_t a, input logic [2:0] way);  // 16 bytes at a, within one line
    logic [191:0] d;
    d = {ddat[{a[11:6], way, a[5:3] + 3'd2}], ddat[{a[11:6], way, a[5:3] + 3'd1}], ddat[{a[11:6], way, a[5:3]}]};
    return 128'(d >> {a[2:0], 3'b0});
  endfunction
  function automatic xlen_t ext(input xlen_t d, input logic [1:0] sz, input logic [1:0] uns);
    case (sz)
      2'd0: return {{56{d[7]  & ~uns[0]}}, d[7:0]};
      2'd1: return {{48{uns[1] | d[15] & ~uns[0]}}, d[15:0]};
      2'd2: return {{32{uns[1] | d[31] & ~uns[0]}}, d[31:0]};
      default: return d;
    endcase
  endfunction
  function automatic logic crosses(input xlen_t a, input logic [2:0] sz);
    return ({1'b0, a[5:0]} + (7'd1 << sz)) > 7'd64;
  endfunction
  function automatic logic overlap(input xlen_t a, input logic [2:0] sa, input xlen_t b, input logic [2:0] sb);
    return (a < b + (64'd1 << sb)) && (b < a + (64'd1 << sa));
  endfunction

  // miss registers and write-back buffer
  logic         ms_v [NMSHR], ms_sent [NMSHR];
  logic [57:0]  ms_line [NMSHR];
  logic [57:0]  wq_line [4];
  logic [511:0] wq_d [4];
  logic [2:0]   wqw, wqr;
  wire          wq_full  = 3'(wqw - wqr) >= 3'd4;
  wire          wq_empty = wqw == wqr;

  // ---------------------------------------------------------------- replay selection
  logic [NLD-1:0]  rp_v;
  lqid_t [NLD-1:0] rp_i;
  always_comb begin
    logic [1:0] n;
    n = 0; rp_v = '0; rp_i = '0;
    for (int k = 0; k < NLQ; k++) begin
      lqid_t i;
      i = lq_head + lqid_t'(k);
      if (n < NLD && lq_v[i[LQL-1:0]] && lq_st[i[LQL-1:0]] == L_RDY) begin
        rp_v[n[0]] = 1; rp_i[n[0]] = i; n = n + 1;
      end
    end
  end
  // a load or store whose translation was missing tries again when its walk has ended
  function automatic logic walked(input logic [2:0] k); return k[2] ? !(&wks_v) : !(|(wks_v & NDW'(4'd1 << k[1:0]))); endfunction
  logic            srp_v;
  sqid_t           srp_i;
  always_comb begin
    srp_v = 0; srp_i = '0;
    for (int k = NSQ-1; k >= 0; k--) if (sq_tw[SQL'(sq_head + sqid_t'(k))] && walked(sq_wk[SQL'(sq_head + sqid_t'(k))])) begin srp_v = 1; srp_i = sq_head + sqid_t'(k); end
  end
  assign ld_block = {srp_v, rp_v};

  // ---------------------------------------------------------------- pipeline
  typedef struct packed {
    logic v, rdv; logic [1:0] uns; logic rp, phys, vec, nul, bad;
    lqid_t lq; robid_t rob; preg_t pd; sqid_t sqt; logic [2:0] size; xlen_t a, x; logic [31:0] imm; xlen_t pc;      // x: index, already shifted
  } lp_t;
  lp_t [NLD-1:0] rr, ag, m1;
  typedef struct packed {logic v; sqid_t sq; robid_t rob; logic [2:0] size; xlen_t a; logic [31:0] imm; logic vec; logic [15:0] bm;} sp_t;
  sp_t srr, sag, sm1, sm2;
  logic sm2_px; xlen_t sm2_a2;

  function automatic logic dead(input robid_t r); return cf || (kill.valid && younger(r, kill.rob)); endfunction

  always_ff @(posedge clk) begin
    for (int p = 0; p < NLD; p++) begin
      logic [LQL-1:0] i;
      i = rp_i[p][LQL-1:0];
      rr[p] <= '{rp_v[p] && !dead(lq_rob[i]) && !rst, lq_rdv[i], lq_uns[i], 1'b1, lq_phys[i], lq_vec[i], 1'b0, 1'b0, rp_i[p], lq_rob[i], lq_pd[i], lq_sqt[i],
                 lq_size[i], lq_addr[i], 64'b0, 32'b0, lq_pc[i]};
      if (rl_v[p]) ag[p] <= '{!dead(rl[p].rob) && !rst, rl[p].rdv && !rl[p].isv, {rl[p].fbox, rl[p].muns}, 1'b0, 1'b0, rl[p].isv, rl[p].isv && rl_bm[p] == 0, rl[p].isv && rl_bad[p], rl[p].lq, rl[p].rob, rl[p].pd, rl[p].sq,
                              rl[p].isv ? rl_sz[p] : 3'(rl[p].msize), rl_a[p], rl[p].isv ? 64'b0 : (rl[p].uw ? 64'(rl_x[p][31:0]) : rl_x[p]) << rl[p].ash, rl[p].imm, rl[p].pc};
      else begin ag[p] <= rr[p]; ag[p].v <= rr[p].v && !dead(rr[p].rob) && !rst; end
      m1[p] <= ag[p];
      m1[p].v <= ag[p].v && !dead(ag[p].rob) && !rst;
      m1[p].a <= pm(ag[p].a + ag[p].x + {{32{ag[p].imm[31]}}, ag[p].imm}, ctx);
    end
    srr <= '{srp_v && !dead(sq_rob[srp_i[SQL-1:0]]) && !rst, srp_i, sq_rob[srp_i[SQL-1:0]], sq_size[srp_i[SQL-1:0]], sq_addr[srp_i[SQL-1:0]], 32'b0, sq_vec[srp_i[SQL-1:0]], sq_bm[srp_i[SQL-1:0]]};
    if (rs_v) sag <= '{!dead(rs.rob) && !rst, rs.sq, rs.rob, rs.isv ? rl_sz[NLD] : 3'(rs.msize), rs_a, rs.imm, rs.isv, rs.isv ? rl_bm[NLD] : 16'((17'd1 << (5'd1 << rs.msize)) - 17'd1)};
    else begin sag <= srr; sag.v <= srr.v && !dead(srr.rob) && !rst; end
    sm1 <= sag;
    sm1.v <= sag.v && !dead(sag.rob) && !rst;
    sm1.a <= sag_a;
    sm2 <= sm1; sm2.v <= s_ok && !rst; sm2.a <= s_pa; sm2_px <= s_px; sm2_a2 <= {s_line2, 6'b0};
  end
  xlen_t sag_a;
  assign sag_a = pm(sag.a + {{32{sag.imm[31]}}, sag.imm}, ctx);

  // ---------------------------------------------------------------- M1: translation and protection
  // ports: loads, second page of loads, store, second page of the store, atomic
  localparam int TP = 2*NLD + 3;
  wire ns_mgmt = ns_op == S_CBO && !ns_cbo[2];      // needs read permission, but its faults are store faults
  wire ns_isld = ns_op == S_LR || ns_op == S_VLD || ns_mgmt;
  logic  [TP-1:0]      t_en, t_hit, t_pf, t_nc;
  xlen_t [TP-1:0]      t_va, t_pa;
  logic  [TP-1:0][1:0] t_acc;
  tlb #(.N(NDTLB), .NP(TP)) dtlb(.clk, .rst, .flush(tlb_flush), .flush_flt(cf), .fill_v(tlb_fill), .fill(tlb_e), .ctx({ns_ctx, {(TP-1){ctx}}}), .en(t_en), .va(t_va), .acc(t_acc),
    .hit(t_hit), .pf(t_pf), .pa(t_pa), .nc(t_nc));
  function automatic logic px(input xlen_t a, input logic [2:0] sz); return ({1'b0, a[11:0]} + (13'd1 << sz)) > 13'd4096; endfunction
  function automatic logic prot(input xlen_t a, input logic [1:0] acc);           // access fault
    return (!is_ram(a) && !is_dev(a)) || !pmp_ok(a, ctx.prv, acc, pmpcfg, pmpaddr);
  endfunction
  function automatic logic misal(input xlen_t a, input logic [2:0] sz); return (a[3:0] & 4'((5'd1 << sz) - 5'd1)) != 0; endfunction
  logic  [NLD-1:0]       m_tm, m_flt, m_pf, m_unc;
  logic  [NLD-1:0][57:0] m_line2;
  xlen_t [NLD-1:0]       m_pa, m_tval;
  logic                  s_tm, s_flt, s_pf, s_ok, s_px, ns_tm;
  logic  [57:0]          s_line2;
  logic  [NLD:0][2:0]    tw;                   // the walk to wait for: loads, store
  xlen_t                 s_pa, s_tval;
  always_comb begin
    for (int p = 0; p < NLD; p++) begin
      t_va[p] = m1[p].a;                               t_acc[p] = 2'd0;     t_en[p] = m1[p].v && !m1[p].phys && !m1[p].nul;
      t_va[NLD+p] = {m1[p].a[63:12] + 52'd1, 12'b0};   t_acc[NLD+p] = 2'd0; t_en[NLD+p] = t_en[p] && px(m1[p].a, m1[p].size);
    end
    t_va[2*NLD] = sm1.a;                               t_acc[2*NLD] = 2'd1;   t_en[2*NLD] = sm1.v && sm1.bm != 0;
    t_va[2*NLD+1] = {sm1.a[63:12] + 52'd1, 12'b0};     t_acc[2*NLD+1] = 2'd1; t_en[2*NLD+1] = sm1.v && sm1.bm != 0 && px(sm1.a, sm1.size);
    t_va[2*NLD+2] = ns_addr;                           t_acc[2*NLD+2] = ns_hx ? 2'd3 : ns_isld ? 2'd0 : 2'd1; t_en[2*NLD+2] = ns_v;
  end
  always_comb begin
    for (int p = 0; p < NLD; p++) begin
      logic x, pg;
      x = crosses(m1[p].a, m1[p].size); pg = px(m1[p].a, m1[p].size);
      m_pa[p] = t_pa[p]; m_line2[p] = pg ? t_pa[NLD+p][63:6] : t_pa[p][63:6] + 58'd1;
      m_tm[p] = m1[p].v && !m1[p].nul && (!t_hit[p] || !t_hit[NLD+p]);
      m_flt[p] = 0; m_pf[p] = 0; m_tval[p] = m1[p].a;
      m_unc[p] = m1[p].phys ? lq_unc[m1[p].lq[LQL-1:0]] : t_nc[p] || m_pa[p] < RAMBASE;
      if (m1[p].v && !m_tm[p] && !m1[p].phys && !m1[p].nul) begin
        if (t_pf[p] || prot(m_pa[p], 2'd0) || (t_nc[p] && misal(m1[p].a, m1[p].size))) begin m_flt[p] = 1; m_pf[p] = t_pf[p]; end
        else if (x && ((pg && (t_pf[NLD+p] || t_nc[NLD+p])) || prot({m_line2[p], 6'b0}, 2'd0))) begin
          m_flt[p] = 1; m_pf[p] = pg && t_pf[NLD+p]; m_tval[p] = {m1[p].a[63:6] + 58'd1, 6'b0};
        end
        if (m1[p].vec && (!is_ram(m_pa[p]) || t_nc[p])) m_flt[p] = 1;
      end
    end
    s_px = px(sm1.a, sm1.size);
    s_pa = t_pa[2*NLD]; s_line2 = s_px ? t_pa[2*NLD+1][63:6] : s_pa[63:6] + 58'd1;
    s_tm = sm1.v && sm1.bm != 0 && (!t_hit[2*NLD] || !t_hit[2*NLD+1]);
    s_flt = 0; s_pf = 0; s_tval = sm1.a;
    if (sm1.v && !s_tm && sm1.bm != 0) begin
      if (t_pf[2*NLD] || prot(s_pa, 2'd1) || (t_nc[2*NLD] && misal(sm1.a, sm1.size))) begin s_flt = 1; s_pf = t_pf[2*NLD]; end
      else if (crosses(sm1.a, sm1.size) && ((s_px && (t_pf[2*NLD+1] || t_nc[2*NLD+1])) || prot({s_line2, 6'b0}, 2'd1))) begin
        s_flt = 1; s_pf = s_px && t_pf[2*NLD+1]; s_tval = {sm1.a[63:6] + 58'd1, 6'b0};
      end
      if (sm1.vec && (!is_ram(s_pa) || t_nc[2*NLD])) s_flt = 1;
    end
    s_ok = sm1.v && !s_tm && !s_flt && !dead(sm1.rob);
    ns_tm = ns_v && !t_hit[2*NLD+2];
    // one new walk per cycle, unless the page is being walked already: the atomic at the head first, then the store, then the loads
    walk_v = 0; walk_va = '0; walk_ns = 0; walk_id = '0;
    for (int k = NDW-1; k >= 0; k--) if (!wks_v[k]) walk_id = 2'(k);
    for (int p = NLD-1; p >= -1; p--) begin
      logic tm; xlen_t a; int i;
      i = p < 0 ? NLD : p;
      tm = p < 0 ? s_tm && !dead(sm1.rob) : m_tm[i] && !dead(m1[i].rob);
      a = p < 0 ? (t_hit[2*NLD] ? t_va[2*NLD+1] : t_va[2*NLD]) : t_hit[i] ? t_va[NLD+i] : t_va[i];
      tw[i] = 3'd4;
      for (int k = 0; k < NDW; k++) if (wks_v[k] && !wks_ns[k] && wks_vpn[k] == a[58:12]) tw[i] = 3'(k);
      if (tm && tw[i][2]) begin walk_v = 1; walk_va = a; end
    end
    if (ns_tm && !ns_sent && (wks_v & wks_ns) == '0) begin walk_v = 1; walk_va = ns_addr; walk_ns = 1; end
    if (&wks_v) walk_v = 0;
    for (int i = 0; i <= NLD; i++) begin
      xlen_t a;
      a = i == NLD ? (t_hit[2*NLD] ? t_va[2*NLD+1] : t_va[2*NLD]) : t_hit[i] ? t_va[NLD+i] : t_va[i];
      if (walk_v && !walk_ns && tw[i][2] && a[58:12] == walk_va[58:12]) tw[i] = 3'(walk_id);
    end
  end
  look_t pw_l;
  assign pw_l = look(pw_pa[63:6]);
  assign pw_ack = pw_v && pw_l.hit && !fill_go;
  assign pw_d = 64'(rdline(pw_pa, pw_l.way));

  // ---------------------------------------------------------------- M1: load lookup
  // a store that crosses a page touches two unrelated physical ranges
  function automatic logic hits_store(input xlen_t a, input logic [2:0] sz, input xlen_t sa, input logic [2:0] ssz, input logic spx, input xlen_t sa2);
    return overlap(a, sz, sa, ssz) || (spx && overlap(a, sz, sa2, ssz));
  endfunction
  // Loads that should wait for the address of an older store.  A collision sets the count to 3; a wait that found no store to
  // take data from lowers it, one that did sets it to 3 again, and the load waits while it is 2 or more.
  logic [1:0]      waitcf [1024];
  logic [1023:0]   waitpc;                     // the entry is in use
  logic [1023:0]   waitall;                    // of all older stores: the one they collided with varies
  logic [SQL-1:0]  waitdst [1024];             // otherwise only of this one, counted back from the load
  logic [NLD-1:0]  m_wall;                     // this load waits for all
  logic [15:0]     waitage;
  sqid_t           sq_unk;                     // oldest store without an address
  always_comb begin
    sq_unk = sq_tail;
    for (int k = NSQ-1; k >= 0; k--)
      if (sqid_t'(k) < sqid_t'(sq_tail - sq_head) && !sq_av[SQL'(sq_head + sqid_t'(k))]) sq_unk = sq_head + sqid_t'(k);
  end

  lst_t  [NLD-1:0] m_st;
  logic  [NLD-1:0] m_fwd, m_cov, m_miss;
  sqid_t [NLD-1:0] m_src;
  vreg_t [NLD-1:0] m_d;
  look_t [NLD-1:0] m_l;
  always_comb
    for (int p = 0; p < NLD; p++) begin
      logic found;
      xlen_t diff;
      sqid_t wd;
      m_wall[p] = waitall[m1[p].pc[10:1]];
      wd = m1[p].sqt - sqid_t'(waitdst[m1[p].pc[10:1]]) - 1'b1;
      found = 0; m_fwd[p] = 0; m_cov[p] = 0; m_src[p] = '0; m_miss[p] = 0; m_d[p] = '0; m_st[p] = L_DONE;
      m_l[p] = look(m_pa[p][63:6]);
      if (m_tm[p]) m_st[p] = L_TLBW;
      else if (m1[p].v && !m1[p].nul) begin
        for (int k = 0; k < NSQ; k++) begin
          sqid_t i;
          i = m1[p].sqt - sqid_t'(k) - 1'b1;
          if (!found && sqid_t'(k) < sqid_t'(m1[p].sqt - sq_head) && sq_av[i[SQL-1:0]] && sq_bm[i[SQL-1:0]] != 0
              && hits_store(m_pa[p], m1[p].size, sq_addr[i[SQL-1:0]], sq_size[i[SQL-1:0]], sq_px[i[SQL-1:0]], {sq_line2[i[SQL-1:0]], 6'b0})) begin
            found = 1; m_src[p] = i;
          end
        end
        diff = m_pa[p] - sq_addr[m_src[p][SQL-1:0]];
        m_cov[p] = found && !sq_px[m_src[p][SQL-1:0]] && diff[63:4] == 0
                   && (16'((17'd1 << (5'd1 << m1[p].size)) - 17'd1) & ~(sq_bm[m_src[p][SQL-1:0]] >> diff[3:0])) == 0 && 5'(diff[3:0]) + (5'd1 << m1[p].size) <= 5'd16;
        if (m_flt[p]) m_st[p] = L_DONE;
        else if (m_unc[p] || crosses(m_pa[p], m1[p].size)) m_st[p] = L_HEAD;
        else if (waitpc[m1[p].pc[10:1]] && waitcf[m1[p].pc[10:1]][1] && sqid_t'(m1[p].sqt - sq_head) <= sqid_t'(NSQ)
                 && (m_wall[p] ? sqid_t'(m1[p].sqt - sq_head) > sqid_t'(sq_unk - sq_head)
                               : sqid_t'(m1[p].sqt - sq_head) > sqid_t'(waitdst[m1[p].pc[10:1]]) && !sq_av[wd[SQL-1:0]])) begin
          m_st[p] = L_ADW; if (!m_wall[p]) m_src[p] = wd;
        end
        else if (found) begin
          if (m_cov[p] && sq_dv[m_src[p][SQL-1:0]]) begin
            m_fwd[p] = 1; m_d[p] = sq_data[m_src[p][SQL-1:0]] >> {diff[3:0], 3'b0};
          end else m_st[p] = L_SQW;
        end else if (m_l[p].hit) m_d[p] = rdline(m_pa[p], m_l[p].way);
        else begin m_st[p] = L_MSW; m_miss[p] = 1; end
      end
    end

  // ---------------------------------------------------------------- uncached accesses and atomics
  typedef enum logic [2:0] {IO_IDLE, IO_LD, IO_ST, IO_X, IO_NS} iost_t; // IO_X: load crossing a line; IO_NS: vector element
  iost_t iost;
  wire [LQL-1:0] lh = lq_head[LQL-1:0];
  wire [SQL-1:0] sh = sq_head[SQL-1:0];
  wire io_ld_ok = lq_v[lh] && lq_st[lh] == L_HEAD && lq_rob[lh] == rob_head && sq_head == lq_sqt[lh] && !cf;
  wire dr_pend  = sq_head != sq_cp;                       // a committed store waits to be written
  wire dr_nul   = sq_bm[sh] == 0;                         // nothing to write
  wire dr_io    = sq_unc[sh] && !dr_nul;
  assign io_busy = iost == IO_LD || iost == IO_X;
  assign io_v    = iost inside {IO_LD, IO_ST, IO_NS};
  assign io_we   = iost == IO_ST || (iost == IO_NS && ns_op == S_VST);
  assign io_addr = iost == IO_NS ? ns_pa : io_we ? sq_addr[sh] : lq_addr[lh];
  assign io_size = iost == IO_NS ? ns_size : io_we ? sq_size[sh][1:0] : lq_size[lh][1:0];
  assign io_wd   = iost == IO_NS ? ns_wd : sq_data[sh][63:0];
  assign sq_idle = !dr_pend && iost == IO_IDLE;
  always_ff @(posedge clk)
    if (rst) iost <= IO_IDLE;
    else case (iost)
      IO_IDLE: if (dr_pend && dr_io) iost <= IO_ST; else if (io_ld_ok) iost <= lq_unc[lh] ? IO_LD : IO_X;
               else if (ns_r && !ns_bad && ns_unc && !dr_pend && !ns_chk) iost <= IO_NS;
      IO_X: if (x_go) iost <= IO_IDLE;
      default: if (io_ack) iost <= IO_IDLE;
    endcase

  logic  fill_go;
  look_t dr_l, ns_l;
  assign dr_l = look(sq_addr[sh][63:6]);
  // second line of an access that crosses a line boundary
  look_t dr_l2, x_l, x_l2;
  wire [57:0] dr_n2 = sq_line2[sh];
  wire [57:0] x_n1 = lq_addr[lh][63:6], x_n2 = lq_line2[lh];
  wire   dr_x = crosses(sq_addr[sh], sq_size[sh]);
  assign dr_l2 = look(dr_n2);
  assign x_l = look(x_n1);
  assign x_l2 = look(x_n2);
  wire   x_go = iost == IO_X && x_l.hit && x_l2.hit && !fill_go;
  vreg_t x_d;                                                       // 16 bytes, words 8 and up from the second line
  always_comb begin
    logic [191:0] d;
    for (int k = 0; k < 3; k++) begin
      logic [3:0] w;
      w = 4'(lq_addr[lh][5:3]) + 4'(k);
      d[64*k +: 64] = w[3] ? ddat[{x_n2[5:0], x_l2.way, w[2:0]}] : ddat[{x_n1[5:0], x_l.way, w[2:0]}];
    end
    x_d = 128'(d >> {lq_addr[lh][2:0], 3'b0});
  end
  wire   dr_hit = dr_pend && !dr_io && !dr_nul && dr_l.hit && (!dr_x || dr_l2.hit) && !fill_go;
  wire   dr_go  = dr_hit || (dr_pend && dr_nul) || (iost == IO_ST && io_ack);
  assign dr_v = dr_go && !sq_vec[sh]; assign dr_addr = sq_addr[sh]; assign dr_data = sq_data[sh][63:0]; assign dr_size = sq_size[sh][1:0];
  always_comb
    for (int k = 0; k < CW; k++) begin cs_a[k] = sq_addr[cs_i[k]]; cs_l[k] = {sq_line2[cs_i[k]], 6'b0}; cs_d[k] = sq_data[cs_i[k]]; cs_m[k] = sq_bm[cs_i[k]]; end

  logic        resv_v;
  logic [60:0] resv;
  xlen_t       ns_old, ns_new;
  logic        ns_we, ns_hitgo, ns_sent;
  wire xlen_t  ns_pa = t_pa[2*NLD+2];
  wire         ns_pf = t_pf[2*NLD+2];
  wire         ns_r  = ns_v && !ns_sent && !ns_tm;            // translated and not yet performed
  wire         ns_unc = (t_nc[2*NLD+2] || (ns_hv && is_dev(ns_pa))) && ns_op inside {S_VLD, S_VST};
  wire         ns_dev = ns_mgmt && is_dev(ns_pa);             // nothing cached: nothing to do
  assign ns_l = look(ns_pa[63:6]);
  wire ns_bad  = ns_pf || (ns_unc && ns_mis) || (ns_pa & ((64'd1 << ns_size) - 64'd1)) != 0 || !(is_ram(ns_pa) || ns_dev || (ns_hv && is_dev(ns_pa))) || (t_nc[2*NLD+2] && !ns_unc && !ns_mgmt)
                 || !pmp_ok(ns_pa, ns_ctx.prv, ns_isld ? 2'd0 : 2'd1, pmpcfg, pmpaddr) || (ns_hx && !pmp_ok(ns_pa, ns_ctx.prv, 2'd2, pmpcfg, pmpaddr));
  wire ns_scok = resv_v && resv == ns_pa[63:3];
  // cache-block management: write the line back from L1, drop it, then do the same in L2 and wait until memory has it
  typedef enum logic [1:0] {CB_L1, CB_SEND, CB_WAIT} cbst_t;
  cbst_t cbst;
  logic  cb_pend, cb_go, cb_wb;
  always_comb begin cb_pend = 0; for (int m = 0; m < NMSHR; m++) if (ms_v[m] && ms_line[m] == ns_pa[63:6]) cb_pend = 1; end
  assign cb_go = ns_r && !ns_bad && ns_mgmt && !ns_dev && cbst == CB_L1 && sq_idle && !fill_go && !cb_pend && !wq_full && !cl_run;
  assign cb_wb = cb_go && ns_l.hit && ddir[ns_pa[11:6]][ns_l.way];
  assign l2_fl = cbst == CB_SEND && wq_empty;
  assign l2_inv = ns_cbo != 3'd1;
  always_ff @(posedge clk)
    if (rst) cbst <= CB_L1;
    else case (cbst)
      CB_L1:   if (cb_go) cbst <= CB_SEND;
      CB_SEND: if (l2_fl && l2_rdy) cbst <= CB_WAIT;
      default: if (l2_fdone) cbst <= CB_L1;
    endcase
  assign ns_hitgo = ns_r && !ns_bad && ns_mgmt ? ns_dev || (cbst == CB_WAIT && l2_fdone) : ns_unc ? iost == IO_NS ? io_ack : ns_r && !ns_bad && ns_chk :
                    ns_r && !ns_bad && sq_idle && !fill_go && (ns_l.hit || (ns_op == S_SC && !ns_scok));
  always_comb begin
    xlen_t a, b;
    ns_old = ext(ns_unc ? io_rd : 64'(rdline(ns_pa, ns_l.way)), ns_size, 2'b0);
    a = ns_old; b = ext(ns_wd, ns_size, 2'b0);                 // extending the sign keeps unsigned order as well
    case (ns_f5)
      5'b00000: ns_new = a + b;
      5'b00100: ns_new = a ^ b;
      5'b01100: ns_new = a & b;
      5'b01000: ns_new = a | b;
      5'b10000: ns_new = $signed(a) < $signed(b) ? a : b;
      5'b10100: ns_new = $signed(a) < $signed(b) ? b : a;
      5'b11000: ns_new = a < b ? a : b;
      5'b11100: ns_new = a < b ? b : a;
      default:  ns_new = b;                                  // swap, SC
    endcase
    if (ns_op == S_CBO) ns_new = '0;
    ns_we = ns_hitgo && !ns_unc && (ns_op == S_AMO || (ns_op == S_CBO && ns_cbo[2]) || (ns_op == S_VST && !ns_chk) || (ns_op == S_SC && ns_scok));
  end
  always_ff @(posedge clk) begin
    ns_done <= ns_r && (ns_hitgo || ns_bad);
    ns_sent <= ns_v && (ns_sent || (ns_r && (ns_hitgo || ns_bad)));
    ns_exc  <= ns_bad;
    ns_cause <= ns_pf ? (ns_isld && !ns_mgmt ? 4'd13 : 4'd15) : (ns_isld && !ns_mgmt ? 4'd5 : 4'd7);   // misaligned atomics are access faults
    ns_rd   <= ns_op == S_SC ? 64'(!ns_scok) : ns_old;
    if (rst) resv_v <= 0;
    else if (ns_hitgo && ns_op == S_LR) begin resv_v <= 1; resv <= ns_pa[63:3]; end
    else if (ns_hitgo && ns_op == S_SC) resv_v <= 0;
  end

  // ---------------------------------------------------------------- results
  always_comb begin
    for (int p = 0; p < NLD; p++) begin
      wb_v[p]   = m1[p].v && m_st[p] == L_DONE && !m_flt[p] && !m1[p].bad && !dead(m1[p].rob);
      lw_v[p]   = wb_v[p] && m1[p].vec;
      wb_rdv[p] = m1[p].rdv; wb_p[p] = m1[p].pd; wb_rob[p] = m1[p].rob;
      wb_d[p]   = ext(m_d[p][63:0], m1[p].size[1:0], m1[p].uns);
      sp_v[p]   = ag[p].v && ag[p].rdv; sp_p[p] = ag[p].pd;
      sp_bad[p] = m1[p].v && m1[p].rdv && !wb_v[p]; sp_bp[p] = m1[p].pd;
      lx_v[p]   = m1[p].v && m_flt[p] && !m1[p].vec && !dead(m1[p].rob);
      mbn_v[p]  = m1[p].v && m1[p].vec && (m_flt[p] || m1[p].bad) && !dead(m1[p].rob); mbn_rob[p] = m1[p].rob;
      lx_rob[p] = m1[p].rob; lx_tval[p] = m_tval[p]; lx_pf[p] = m_pf[p];
    end
    wb_v[NLD] = (iost == IO_LD && io_ack) || x_go; wb_rdv[NLD] = lq_rdv[lh] && !lq_vec[lh]; lw_v[NLD] = wb_v[NLD] && lq_vec[lh]; wb_p[NLD] = lq_pd[lh]; wb_rob[NLD] = lq_rob[lh];
    wb_d[NLD] = ext(iost == IO_X ? x_d[63:0] : io_rd, lq_size[lh][1:0], lq_uns[lh]);
    sta_v = sm2.v && !dead(sm2.rob); sta_rob = sm2.rob;      // together with the ordering check
    lx_v[NLD] = sm1.v && s_flt && !sm1.vec && !dead(sm1.rob); mbn_v[NLD] = sm1.v && s_flt && sm1.vec && !dead(sm1.rob); mbn_rob[NLD] = sm1.rob; lx_rob[NLD] = sm1.rob; lx_tval[NLD] = s_tval; lx_pf[NLD] = s_pf;
  end

  always_ff @(posedge clk) begin
    for (int p = 0; p < NLD; p++) begin
      logic [LQL-1:0] i;
      i = m1[p].lq[LQL-1:0];
      vl_v[p] <= lw_v[p] && !rst; vl_p[p] <= m1[p].pd; vl_o[p] <= lq_old[i]; vl_d[p] <= m_d[p]; vl_bm[p] <= lq_bm[i]; vl_fm[p] <= lq_fm[i];
    end
    vl_v[NLD] <= lw_v[NLD] && !rst; vl_p[NLD] <= lq_pd[lh]; vl_o[NLD] <= lq_old[lh]; vl_d[NLD] <= x_d; vl_bm[NLD] <= lq_bm[lh]; vl_fm[NLD] <= lq_fm[lh];
  end

  // ---------------------------------------------------------------- ordering violations
  logic        nc_v;                            // an atomic wrote memory in the previous cycle
  xlen_t       nc_a;
  logic [2:0]  nc_s;
  wire         ns_zero = ns_op == S_CBO;
  wire         pw_wr = pw_we && pw_ack;         // the walker sets accessed/dirty bits: the model's memory follows
  always_ff @(posedge clk) begin
    vs_v <= ((ns_we && ns_op == S_VST) || (iost == IO_NS && io_ack && io_we) || pw_wr) && !rst;
    vs_a <= pw_wr ? pw_pa : ns_pa; vs_d <= pw_wr ? pw_wd : ns_wd; vs_s <= pw_wr ? 2'd3 : ns_size;
  end
  always_ff @(posedge clk) begin nc_v <= ns_we && !rst; nc_a <= ns_zero ? {ns_pa[63:6], 6'b0} : ns_pa; nc_s <= ns_zero ? 3'd6 : 3'(ns_size); end
  always_comb begin
    viol_v = '0; viol_rob = '0;
    for (int k = NLQ-1; k >= 0; k--) begin
      logic [LQL-1:0] i;
      sqid_t sd;
      i = LQL'(lq_head + lqid_t'(k));
      sd = lq_src[i] - sm2.sq;                  // not negative: forwarded from this store or a younger one
      if (lq_v[i] && lq_st[i] == L_DONE) begin
        if (sm2.v && sm2.bm != 0 && younger(lq_rob[i], sm2.rob) && hits_store(lq_addr[i], lq_size[i], sm2.a, sm2.size, sm2_px, sm2_a2)
            && !(lq_fwd[i] && !sd[SQL])) begin viol_v[0] = 1; viol_rob[0] = lq_rob[i]; end
        if (nc_v && lq_rob[i] != rob_head && overlap(lq_addr[i], lq_size[i], nc_a, nc_s)) begin
          viol_v[1] = 1; viol_rob[1] = lq_rob[i]; end
      end
    end
  end

  // ---------------------------------------------------------------- stride prefetcher, trained by first-time loads
  typedef struct packed {logic [7:0] tag; logic [47:0] last; logic signed [15:0] stride; logic [1:0] conf;} pf_t;
  pf_t          pft [256];
  logic [57:0]  pfq [8];
  logic [3:0]   pfw, pfr;
  wire [57:0]   pfl = pfq[pfr[2:0]];

  // ---------------------------------------------------------------- fills and write-backs
  wire [57:0] fl = ms_line[f_id];
  logic [2:0] vic;
  logic       vic_d;
  logic [W-1:0] newref;
  always_comb begin
    vic = '0;
    for (int w = W-1; w >= 0; w--) if (!dref[fl[5:0]][w]) vic = 3'(w);
    for (int w = W-1; w >= 0; w--) if (!dval[fl[5:0]][w]) vic = 3'(w);
    vic_d = dval[fl[5:0]][vic] && ddir[fl[5:0]][vic];
  end
  logic cl_run;
  assign f_rdy   = (!vic_d || !wq_full) && !cl_run;
  assign fill_go = f_v && f_rdy;

  logic           ms_any;                    // a miss register is free
  always_comb begin ms_any = 0; for (int m = 0; m < NMSHR; m++) if (!ms_v[m]) ms_any = 1; end
  logic [MSL-1:0] sendi;
  logic           sendv;
  always_comb begin
    sendv = 0; sendi = '0;
    for (int m = NMSHR-1; m >= 0; m--) if (ms_v[m] && !ms_sent[m]) begin sendv = 1; sendi = MSL'(m); end
    l2_we = !wq_empty; l2_v = l2_we || l2_fl || sendv; l2_id = sendi;
    l2_line = l2_we ? wq_line[wqr[1:0]] : l2_fl ? ns_pa[63:6] : ms_line[sendi]; l2_wd = wq_d[wqr[1:0]];
  end

  logic [8:0] cl_i;
  assign clean_done = cl_run && cl_i == 9'd511 && !ddir[cl_i[8:3]][cl_i[2:0]] && wq_empty;

  function automatic logic [W-1:0] touch(input logic [W-1:0] r, input logic [2:0] w);
    touch = r | (8'd1 << w);
    if (&touch) touch = 8'd1 << w;
  endfunction

  always_ff @(posedge clk) begin
    ev_dmiss <= 0; ev_pf <= 0; ev_fwd <= m1[0].v && m_fwd[0];
    if (rst) begin
      for (int i = 0; i < NLQ; i++) lq_v[i] <= 0;
      for (int i = 0; i < NSQ; i++) begin sq_av[i] <= 0; sq_dv[i] <= 0; sq_tw[i] <= 0; end
      for (int i = 0; i < 64; i++) begin dval[i] <= 0; ddir[i] <= 0; dref[i] <= 0; end
      for (int i = 0; i < NMSHR; i++) begin ms_v[i] <= 0; ms_sent[i] <= 0; end
      for (int i = 0; i < 256; i++) pft[i] <= '0;
      wqw <= 0; wqr <= 0; lq_head <= 0; sq_head <= 0; sq_cp <= 0; waitpc <= '0; waitage <= 0; pfw <= 0; pfr <= 0;
      cl_run <= 0; cl_i <= 0;
    end else begin
      // sleeping loads wake
      for (int i = 0; i < NLQ; i++) begin
        case (lq_st[i])
          L_SQW: if (sqid_t'(lq_wsq[i] - sq_head) >= sqid_t'(NSQ) || (lq_cov[i] && sq_dv[lq_wsq[i][SQL-1:0]])) lq_st[i] <= L_RDY;
          L_ADW: if (lq_wall[i] ? sqid_t'(lq_sqt[i] - sq_head) > sqid_t'(NSQ) || sqid_t'(lq_sqt[i] - sq_head) <= sqid_t'(sq_unk - sq_head)
                                : sqid_t'(lq_wsq[i] - sq_head) >= sqid_t'(NSQ) || sq_av[lq_wsq[i][SQL-1:0]]) lq_st[i] <= L_RDY;
          L_MSW: if (!ms_v[lq_ms[i]] || ms_line[lq_ms[i]] != lq_addr[i][63:6]) lq_st[i] <= L_RDY;
          L_TLBW: if (walked(lq_wk[i])) lq_st[i] <= L_RDY;
          L_FULL: if (ms_any) lq_st[i] <= L_RDY;
          default: ;
        endcase
        if (kill.valid && younger(lq_rob[i], kill.rob)) lq_v[i] <= 0;
      end
      for (int p = 0; p < NLD; p++) if (rp_v[p]) lq_st[rp_i[p][LQL-1:0]] <= L_INF;

      for (int p = 0; p < NLD; p++) if (rl_v[p] && rl[p].isv) begin
        logic [LQL-1:0] i;
        i = rl[p].lq[LQL-1:0];
        lq_bm[i] <= rl_bm[p]; lq_fm[i] <= rl_fm[p]; lq_size[i] <= rl_sz[p];
      end

      // load lookup results
      for (int p = 0; p < NLD; p++)
        if (m1[p].v && !dead(m1[p].rob)) begin
          logic [LQL-1:0] i;
          i = m1[p].lq[LQL-1:0];
          lq_addr[i] <= m_tm[p] ? m1[p].a : m_pa[p]; lq_phys[i] <= !m_tm[p]; lq_unc[i] <= m_unc[p]; if (!m1[p].phys) lq_line2[i] <= m_line2[p];
          lq_wk[i] <= tw[p]; lq_st[i] <= m_st[p]; lq_fwd[i] <= m_fwd[p]; lq_src[i] <= m_src[p];
          lq_wsq[i] <= m_src[p]; lq_cov[i] <= m_cov[p]; lq_wall[i] <= m_wall[p];
          lq_wtd[i] <= m_st[p] == L_ADW;
          if (m1[p].rp && lq_wtd[i] && m_st[p] != L_ADW) begin
            logic [9:0] x; x = m1[p].pc[10:1];
            waitcf[x] <= m_st[p] == L_SQW || m_fwd[p] ? {1'b1, 1'b1} : waitcf[x] - 2'(waitcf[x] != 0);
          end
          if (!m_tm[p] && m_l[p].hit) dref[m_pa[p][11:6]] <= touch(dref[m_pa[p][11:6]], m_l[p].way);
        end
      if (wb_v[NLD]) lq_st[lh] <= L_DONE;

      // store address and data
      if (srp_v) sq_tw[srp_i[SQL-1:0]] <= 0;
      // before the update from sm1: that entry's sq_rob is still the previous owner's
      if (kill.valid) for (int i = 0; i < NSQ; i++) if (younger(sq_rob[i], kill.rob)) sq_tw[i] <= 0;
      if (sm1.v && !dead(sm1.rob)) begin
        logic [SQL-1:0] q;
        q = sm1.sq[SQL-1:0];
        sq_addr[q] <= s_tm ? sm1.a : s_pa; sq_size[q] <= sm1.size; sq_line2[q] <= s_line2; sq_px[q] <= s_px; sq_unc[q] <= t_nc[2*NLD] || s_pa < RAMBASE; sq_rob[q] <= sm1.rob; sq_vec[q] <= sm1.vec; sq_bm[q] <= sm1.bm;
        sq_av[q] <= s_ok; sq_tw[q] <= s_tm; sq_wk[q] <= tw[NLD];
      end
      if (cf) for (int i = 0; i < NSQ; i++) sq_tw[i] <= 0;
      for (int k = 0; k < NSTD; k++) if (sd_v[k]) begin sq_data[sd_sq[k][SQL-1:0]] <= sd_d[k]; sq_dv[sd_sq[k][SQL-1:0]] <= 1; end

      // allocation
      if (al_go) for (int d = 0; d < DW; d++) if (al_v[d]) begin
        logic [LQL-1:0] i;
        i = al[d].lq[LQL-1:0];
        if (al[d].fu == FU_LD) begin
          lq_v[i] <= 1; lq_st[i] <= L_ISSQ; lq_pc[i] <= al[d].pc; lq_size[i] <= 3'(al[d].msize); lq_vec[i] <= al[d].isv; lq_old[i] <= al[d].ps3; lq_uns[i] <= {al[d].fbox, al[d].muns};
          lq_rdv[i] <= al[d].rdv && !al[d].isv; lq_pd[i] <= al[d].pd; lq_rob[i] <= al[d].rob; lq_sqt[i] <= al[d].sq; lq_fwd[i] <= 0; lq_phys[i] <= 0;
        end
        if (al[d].fu == FU_ST) begin sq_av[al[d].sq[SQL-1:0]] <= 0; sq_dv[al[d].sq[SQL-1:0]] <= 0; sq_tw[al[d].sq[SQL-1:0]] <= 0; end
      end

      // commit
      for (int k = 0; k < CW; k++) if (4'(k) < cm_ld) lq_v[LQL'(lq_head + lqid_t'(k))] <= 0;
      lq_head <= lq_head + lqid_t'(cm_ld);
      sq_cp   <= sq_cp + sqid_t'(cm_st);
      if (cf) begin for (int i = 0; i < NLQ; i++) lq_v[i] <= 0; end

      // memory dependence predictor
      waitage <= waitage + 1;
      if (&waitage) waitpc <= '0;
      if (viol_v[0]) for (int i = 0; i < NLQ; i++) if (lq_v[i] && lq_rob[i] == viol_rob[0]) begin
        logic [9:0] x; logic [SQL-1:0] d;
        x = lq_pc[i][10:1]; d = SQL'(lq_sqt[i] - sm2.sq - 1'b1);
        waitpc[x] <= 1; waitcf[x] <= 3; waitdst[x] <= d; waitall[x] <= waitpc[x] && (waitall[x] || waitdst[x] != d);
      end

      // stores and atomics write the cache
      if (dr_go) sq_head <= sq_head + 1;
      if (dr_hit || ns_we) begin
        xlen_t a; vreg_t d; logic [15:0] bm; logic [2:0] w; logic [191:0] dd; logic [23:0] mm;
        a = ns_we ? ns_pa : sq_addr[sh]; d = ns_we ? 128'(ns_new) : sq_data[sh]; bm = ns_we ? 16'((17'd1 << (5'd1 << ns_size)) - 17'd1) : sq_bm[sh];
        w = ns_we ? ns_l.way : dr_l.way;
        dd = {64'b0, d} << {a[2:0], 3'b0};
        mm = {8'b0, bm} << a[2:0];
        for (int k = 0; k < 3; k++) begin                       // words 8 and up are in the second line
          logic [3:0] x;
          x = 4'(a[5:3]) + 4'(k);
          for (int b = 0; b < 8; b++) if (mm[8*k+b]) begin
            if (x[3]) ddat[{dr_n2[5:0], dr_l2.way, x[2:0]}][b*8 +: 8] <= dd[64*k + 8*b +: 8];
            else ddat[{a[11:6], w, x[2:0]}][b*8 +: 8] <= dd[64*k + 8*b +: 8];
          end
        end
        if (!ns_we && dr_x) ddir[dr_n2[5:0]][dr_l2.way] <= 1;
        ddir[a[11:6]][w] <= 1;
        dref[a[11:6]] <= touch(dref[a[11:6]], w);
      end

      if (pw_wr) begin ddat[{pw_pa[11:6], pw_l.way, pw_pa[5:3]}] <= pw_wd; ddir[pw_pa[11:6]][pw_l.way] <= 1; end
      if (ns_we && ns_zero) begin
        for (int k = 0; k < 8; k++) ddat[{ns_pa[11:6], ns_l.way, 3'(k)}] <= '0;
      end
      if (cb_wb) begin
        wq_line[wqw[1:0]] <= ns_pa[63:6]; wqw <= wqw + 1; ddir[ns_pa[11:6]][ns_l.way] <= 0;
        for (int k = 0; k < 8; k++) wq_d[wqw[1:0]][k*64 +: 64] <= ddat[{ns_pa[11:6], ns_l.way, 3'(k)}];
      end
      if (cb_go && ns_l.hit && ns_cbo != 3'd1) dval[ns_pa[11:6]][ns_l.way] <= 0;

      // line returned from L2
      if (l2_v && l2_rdy) begin if (l2_we) wqr <= wqr + 1; else if (!l2_fl) ms_sent[sendi] <= 1; end
      if (fill_go) begin
        ms_v[f_id] <= 0;
        if (vic_d) begin
          wq_line[wqw[1:0]] <= {dtag[fl[5:0]][vic], fl[5:0]};
          for (int k = 0; k < 8; k++) wq_d[wqw[1:0]][k*64 +: 64] <= ddat[{fl[5:0], vic, 3'(k)}];
          wqw <= wqw + 1;
        end
        for (int k = 0; k < 8; k++) ddat[{fl[5:0], vic, 3'(k)}] <= f_d[k*64 +: 64];
        dtag[fl[5:0]][vic] <= fl[57:6]; dval[fl[5:0]][vic] <= 1; ddir[fl[5:0]][vic] <= 0;
        dref[fl[5:0]] <= touch(dref[fl[5:0]], vic);
      end

      // FENCE.I write-back sweep
      if (clean_v && !cl_run) begin cl_run <= 1; cl_i <= 0; end
      else if (clean_done) cl_run <= 0;
      else if (cl_run) begin
        if (ddir[cl_i[8:3]][cl_i[2:0]]) begin
          if (!wq_full) begin
            wq_line[wqw[1:0]] <= {dtag[cl_i[8:3]][cl_i[2:0]], cl_i[8:3]};
            for (int k = 0; k < 8; k++) wq_d[wqw[1:0]][k*64 +: 64] <= ddat[{cl_i[8:3], cl_i[2:0], 3'(k)}];
            wqw <= wqw + 1; ddir[cl_i[8:3]][cl_i[2:0]] <= 0;
          end
        end else if (cl_i != 9'd511) cl_i <= cl_i + 1;
      end

      // ---- miss allocation: loads, then the store buffer, an atomic, and prefetches
      begin
        logic         mv [NMSHR];
        logic [57:0]  ml [NMSHR];
        logic [5:0]   nfree;
        for (int m = 0; m < NMSHR; m++) begin mv[m] = ms_v[m]; ml[m] = ms_line[m]; end
        for (int r = 0; r < NLD + 5; r++) begin
          logic want, got; logic [57:0] ln; logic [MSL-1:0] id; look_t pl;
          pl = look(pfl);
          want = 0; ln = '0; got = 0; id = '0;
          if (r < NLD) begin want = m1[r].v && m_miss[r] && !dead(m1[r].rob); ln = m_pa[r][63:6]; end
          else if (r == NLD)     begin want = dr_pend && !dr_io && (!dr_l.hit || (dr_x && !dr_l2.hit)); ln = dr_l.hit ? dr_n2 : sq_addr[sh][63:6]; end
          else if (r == NLD + 1) begin want = ns_r && !ns_bad && !ns_mgmt && !ns_unc && sq_idle && !ns_l.hit && !(ns_op == S_SC && !ns_scok); ln = ns_pa[63:6]; end
          else if (r == NLD + 2) begin want = iost == IO_X && !(x_l.hit && x_l2.hit); ln = x_l.hit ? x_n2 : x_n1; end
          else if (r == NLD + 3) begin want = pw_v && !pw_l.hit; ln = pw_pa[63:6]; end
          else begin
            nfree = 0;
            for (int m = 0; m < NMSHR; m++) nfree += 6'(!mv[m]);
            want = pfw != pfr && nfree > 4 && !pl.hit && !(ns_v && ns_op == S_CBO); ln = pfl;
          end
          if (want) begin
            for (int m = 0; m < NMSHR; m++) if (mv[m] && ml[m] == ln) begin got = 1; id = MSL'(m); end
            if (!got) for (int m = 0; m < NMSHR; m++) if (!got && !mv[m]) begin
              got = 1; id = MSL'(m); mv[m] = 1; ml[m] = ln;
              ms_v[m] <= 1; ms_line[m] <= ln; ms_sent[m] <= 0;
              if (r <= NLD) ev_dmiss <= 1; else if (r == NLD + 4) ev_pf <= 1;
            end
            if (r < NLD) begin
              lq_ms[m1[r].lq[LQL-1:0]] <= id;
              if (!got) lq_st[m1[r].lq[LQL-1:0]] <= L_FULL;
              else if (fill_go && f_id == id) lq_st[m1[r].lq[LQL-1:0]] <= L_RDY;    // the line is arriving right now: look again
            end
          end
        end
        if (pfw != pfr) pfr <= pfr + 1;
      end

      // ---- prefetcher training
      begin
        logic [3:0] w;
        w = pfw;
        for (int p = 0; p < NLD; p++)
          if (m1[p].v && !m1[p].rp && !m_tm[p] && !m_flt[p] && is_ram(m_pa[p]) && !m_unc[p]) begin
            pf_t e; logic signed [47:0] d; logic [63:0] t; logic same;
            e = pft[m1[p].pc[8:1]];
            same = e.tag == m1[p].pc[16:9];
            d = $signed(m_pa[p][47:0] - e.last);
            if (same && d == 48'(e.stride) && d != 0) begin
              if (e.conf != 3) e.conf = e.conf + 1;
              if (e.conf >= 2) begin
                // stay about four lines ahead, or eight strides when strides are longer than a line
                t = (e.stride < 64 && e.stride > -64) ? m_pa[p] + (e.stride > 0 ? 64'd256 : -64'd256)
                                                      : m_pa[p] + 64'(e.stride <<< 3);
                if (4'(w - pfr) < 4'd8 && t[63:6] != m_pa[p][63:6] && is_ram(t) && !nopf && t[63:12] == m_pa[p][63:12])
                  begin pfq[w[2:0]] <= t[63:6]; w = w + 1; end
              end
            end else begin
              if (same && e.conf > 1) e.conf = e.conf - 1;
              else begin e.conf = 0; e.stride = (d > 32767 || d < -32768) ? 16'sd0 : d[15:0]; end
            end
            e.tag = m1[p].pc[16:9]; e.last = m_pa[p][47:0];
            pft[m1[p].pc[8:1]] <= e;
          end
        pfw <= w;
      end
    end
  end
endmodule
