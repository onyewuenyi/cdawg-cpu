// lsu.sv - load/store unit: pipelines, load and store queues, miss registers, atomics and uncached accesses
//   RR  operand read (back end)   AG  address add   M1  D-cache + store queue lookup, result
// Loads run ahead of older stores whose addresses are unknown.  A store that later finds a younger
// load already completed with stale data makes that load refetch at commit, and a PC-indexed table
// makes the load wait next time.  Loads that cannot complete sleep in the load queue and replay.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module lsu import ooo_pkg::*; (
  input  logic               clk, rst, nopf,
  input  logic [HTL-1:0]     hartid,
  input  logic               cf,                    // commit flush: drop everything not committed
  input  logic               irq_take,              // an interrupt is taken in front of the oldest instruction in this cycle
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
  output preg_t [NLD-1:0]    ao_p,                  // old destination of the vector load that adds its address
  input  logic [NLD-1:0]     ao_r,                  // it has been written, or will have been when this load's data is merged
  output preg_t              ow_p,                  // the same for the oldest load that waits for its old destination
  input  logic               ow_r,
  output logic [NLD:0]       mbn_v,                 // vector access that needs the serial unit: a fault, or not RAM
  output robid_t [NLD:0]     mbn_rob,
  input  logic [CW-1:0][SQL-1:0] cs_i,              // committing vector stores, for the checking model
  output xlen_t [CW-1:0]     cs_a, cs_l,
  output vreg_t [CW-1:0]     cs_d,
  output logic [CW-1:0][15:0] cs_m,
  input  logic [NSTD-1:0]    sd_v,
  input  sqid_t [NSTD-1:0]   sd_sq,
  input  vreg_t [NSTD-1:0]   sd_d,
  input  logic [NSTD-1:0]    si_v,                  // store data that is being issued: sd brings it a cycle later
  input  sqid_t [NSTD-1:0]   si_sq,
  output logic [NLD:0]       ld_block,              // a replay takes this port; issue nothing to it
  // completion
  output logic [NLD:0]       wb_v,                  // [NLD] is the uncached path
  output logic [NLD:0]       wb_rdv,
  output preg_t [NLD:0]      wb_p,
  output xlen_t [NLD:0]      wb_d,
  output logic [NLD-1:0]     sp_v, sp_bad,          // early wake-up, and its failure one cycle later
  output preg_t [NLD-1:0]    sp_p, sp_bp,
  output robid_t [NLD:0]     wb_rob,
  output logic [1:0]         sta_v,                 // these stores have their address
  output robid_t [1:0]       sta_rob,
  output logic [NLD:0]       lx_v,                  // address exceptions; [NLD] is the store pipe
  output robid_t [NLD:0]     lx_rob,
  output xlen_t [NLD:0]      lx_tval,
  output logic [NLD:0]       lx_pf,                 // page fault rather than access fault
  output logic [1:0]         viol_v,
  output robid_t [1:0]       viol_rob,
  output logic [NLQ-1:0]     lost_v,                // these loads read a line that another core has taken since
  output robid_t [NLQ-1:0]   lost_rob,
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
  output logic               sq_idle, io_busy,
  // uncached port
  output logic               io_v, io_we,
  output xlen_t              io_addr, io_wd,
  output logic [1:0]         io_size,
  input  logic               io_ack,
  input  xlen_t              io_rd,
  // L2
  output logic               l2_v, l2_we, l2_fl, l2_inv, l2_m,
  output wbk_t               l2_wk,
  input  logic               l2_fdone,
  input  logic [2:0]         ns_cbo,                // cache-block operation: 0 invalidate, 1 clean, 2 flush, 4 zero
  output logic [57:0]        l2_line,
  output logic [1:0]         l2_sp,                 // the region around it that is mapped as one
  output logic [511:0]       l2_wd,
  output logic [5:0]         l2_id,
  input  logic               l2_rdy,
  input  logic               lr_v,                  // from L2: a line or a probe
  input  l1r_t               lr,
  output logic               lr_rdy,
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
  output logic               vs_v,                  // vector element store, for the checking model
  output xlen_t              vs_a, vs_d,
  output logic [1:0]         vs_s,
  output memw_t              mw                     // every write of this core's cache, as it happens
);
  localparam logic [63:0] RAMBASE = 64'h8000_0000;
  // L_FULL: every miss register is taken; L_OLDW: see m_or
  typedef enum logic [3:0] {L_ISSQ, L_INF, L_RDY, L_SQW, L_ADW, L_MSW, L_HEAD, L_DONE, L_TLBW, L_FULL, L_OLDW} lst_t;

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
  logic [1:0]   lq_sp [NLQ];               // the region around it that is mapped as one (see same_span)
  logic         lq_wtd [NLQ];              // has waited for a store address
  logic         lq_wall [NLQ];             // waits for the addresses of all stores before lq_wsq, not only for that of lq_wsq itself
  logic         lq_cov [NLQ];              // the awaited store covers the load, so its data is enough

  logic         sq_av [NSQ], sq_dv [NSQ];
  logic         sq_di [NSQ];               // its data has been issued: here now, or before a load that is sent now can look for it
  xlen_t        sq_addr [NSQ];
  vreg_t        sq_data [NSQ];
  logic [2:0]   sq_size [NSQ];
  logic         sq_vec [NSQ], sq_unc [NSQ];
  stpair_t      sq_pr [NSQ];               // it waits for the translation of a pair
  logic [15:0]  sq_bm [NSQ];               // bytes written; none for a vector store with no active element
  logic [57:0]  sq_line2 [NSQ];
  logic [1:0]   sq_sp [NSQ];
  logic         sq_px [NSQ], sq_tw [NSQ];  // crosses a page; waits for a translation
  logic [2:0]   lq_wk [NLQ], sq_wk [NSQ];  // which page walk it waits for; 4: for any to be free
  robid_t       sq_rob [NSQ];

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

  // miss registers
  logic         ms_v [NMSHR], ms_sent [NMSHR], ms_m [NMSHR];        // ms_m: to write the line
  logic [57:0]  ms_line [NMSHR];
  logic [1:0]   ms_sp [NMSHR];

  // ---------------------------------------------------------------- L1 data cache
  // lookups: loads, page walker, atomic, committed store and its second line, both lines of a crossing load, prefetch
  localparam int NLK = NLD + 8;
  logic  [NLK-1:0][57:0] lk_line;
  look_t [NLK-1:0]       lk;
  vreg_t [NLD+1:0]       rd_d;                 // 16 bytes for each of the loads, the page walker and the atomic
  logic                  fill_go, wq_empty, dc_busy, pr_go, pr_hit, pr_hold;
  wire                   dc_wr = fill_go || (pr_go && pr_hit);
  wbk_t                  wq_k;
  logic  [5:0]           wq_id;
  logic  [57:0]          wq_line, pfl;
  logic  [1:0]           pfs;
  logic  [511:0]         wq_d;
  logic                  pf_v;
  look_t                 pf_l;
  logic  [NLD-1:0]       lt_v;
  // Lines for stores, asked for early.  Only the oldest committed store asked for its line, and a line takes as long as any
  // miss, so stores to one new line after another filled the queue behind it.  wl_i walks the queue from that store to the
  // youngest, one a cycle, and asks for each line that this core may not write yet, in the way a prefetch does.
  sqid_t                 wl_i;
  look_t                 wl_l;
  wire [SQL-1:0]         wl_e    = wl_i[SQL-1:0];
  wire sqid_t            wl_d    = wl_i - sq_head, wl_n = sq_tail - sq_head;
  wire                   wl_in   = wl_d < wl_n;
  wire                   wl_c    = wl_in && sq_av[wl_e] && !sq_unc[wl_e] && sq_bm[wl_e] != 0;       // it has a line to ask for
  wire                   wl_skip = wl_in && sq_av[wl_e] && (sq_unc[wl_e] || sq_bm[wl_e] == 0);
  always_comb begin
    for (int p = 0; p < NLD; p++) begin lk_line[p] = m_pa[p][63:6]; lt_v[p] = m1[p].v && !dead(m1[p].rob) && !m_tm[p]; end
    lk_line[NLD] = pw_pa[63:6]; lk_line[NLD+1] = ns_pa[63:6]; lk_line[NLD+2] = sq_addr[sh][63:6]; lk_line[NLD+3] = dr_n2;
    lk_line[NLD+4] = x_n1; lk_line[NLD+5] = x_n2; lk_line[NLD+6] = pfl; lk_line[NLD+7] = sq_addr[wl_e][63:6];
  end
  assign m_l = lk[NLD-1:0];
  assign pw_l = lk[NLD]; assign ns_l = lk[NLD+1]; assign dr_l = lk[NLD+2]; assign dr_l2 = lk[NLD+3]; assign x_l = lk[NLD+4]; assign x_l2 = lk[NLD+5]; assign pf_l = lk[NLD+6]; assign wl_l = lk[NLD+7];
  dcache #(.NLK(NLK)) dcache(.clk, .rst, .lk_line, .lk, .rd_a({ns_pa, pw_pa, m_pa}), .rd_way({ns_l.way, pw_l.way, m_ways}), .rd_d,
    .x_a(lq_addr[lh]), .x_line2(x_n2), .x_way(x_l.way), .x_way2(x_l2.way), .x_d, .lt_v,
    .st_v(dr_hit || ns_we), .st_a(dcw_a), .st_d(dcw_d), .st_bm(dcw_bm),
    .st_way(ns_we ? ns_l.way : dr_l.way), .st_x(!ns_we && dr_x), .st_line2(dr_n2), .st_way2(dr_l2.way), .st_zero(ns_we && ns_zero), .f_wr(lr.wr), .pr_v(ps_v && !pr_hold), .pr_inv(ps_inv), .pr_line(ps_line), .pr_id(ps_id), .pr_go, .pr_hit, .wq_k, .wq_id,
    .pw_wr, .pw_wd, .cb_v(cb_go && ns_l.hit), .cb_drop(ns_cbo != 3'd1), .f_v, .f_line(ms_line[f_id]), .f_d, .f_rdy, .fill_go,
    .wq_empty, .wq_line, .wq_d, .wq_pop(l2_v && l2_rdy && l2_we), .busy(dc_busy));
  // ---- probes: another core wants a line, or L2 replaces it.  One waits here while later lines pass it.  It is held back for a short
  // while, so that whatever asked for the line gets to use it: after the line has come, between LR and SC, and while an access that
  // crosses into a second line collects both.  Of those two only the lower is held back until both are here: two cores that hold one each
  // and want the other's would otherwise keep swapping them for ever.  All of this has a limit, so a probe is always answered.
  function automatic logic keep2(input logic [57:0] l, a, b, input logic got); return got ? l == a || l == b : l == (a < b ? a : b); endfunction
  wire            f_v = lr_v && !lr.pr;
  wire [MSL-1:0]  f_id = lr.id[MSL-1:0];
  wire [511:0]    f_d = lr.d;
  logic           f_rdy, ps_v, ps_inv;
  logic [57:0]    ps_line, hl_line [4];
  logic [5:0]     ps_id;
  logic [4:0]     hl_t [4];
  logic [1:0]     hl_w;
  logic [7:0]     ps_t, rnd;
  logic [6:0]     resv_t;
  assign lr_rdy = lr.pr ? !ps_v : f_rdy;
  always_comb begin
    pr_hold = ps_t != 0 && ((resv_v && resv_t != 0 && resv[60:3] == ps_line)
              || (dr_pend && !dr_io && dr_x && keep2(ps_line, sq_addr[sh][63:6], dr_n2, dr_l.wr && dr_l2.wr)) || (iost == IO_X && keep2(ps_line, x_n1, x_n2, x_l.hit && x_l2.hit)));
    for (int i = 0; i < 4; i++) if (hl_t[i] != 0 && hl_line[i] == ps_line) pr_hold = 1;
  end
  always_ff @(posedge clk) begin
    rnd <= rst ? 8'(hartid) + 8'd1 : {rnd[6:0], rnd[7] ^ rnd[5] ^ rnd[4] ^ rnd[3]};
    if (ps_t != 0) ps_t <= ps_t - 1;
    if (resv_t != 0) resv_t <= resv_t - 1;
    if (ns_hitgo && ns_op == S_LR) resv_t <= 7'd80;
    for (int i = 0; i < 4; i++) if (hl_t[i] != 0) hl_t[i] <= hl_t[i] - 1;
    if (pr_go) ps_v <= 0;
    if (lr_v && lr.pr && !ps_v) begin ps_v <= 1; ps_inv <= lr.inv; ps_id <= lr.id; ps_line <= lr.d[57:0]; ps_t <= {1'b1, rnd[6:0]}; end
    if (fill_go) begin hl_line[hl_w] <= ms_line[f_id]; hl_t[hl_w] <= 5'd10 + 5'(rnd[2:0]); hl_w <= hl_w + 1; end
    if (rst) begin ps_v <= 0; hl_w <= 0; resv_t <= 0; for (int i = 0; i < 4; i++) hl_t[i] <= 0; end
  end
  wire xlen_t       dcw_a  = ns_we ? ns_pa : dr_two && dr_dn ? sq_addr[sn] : sq_addr[sh];
  wire vreg_t       dcw_d  = ns_we ? 128'(ns_new) : dr_d;
  wire logic [15:0] dcw_bm = ns_we ? 16'((17'd1 << (5'd1 << ns_size)) - 17'd1) : dr_bm;
  logic [NLD-1:0][2:0] m_ways;
  always_comb for (int p = 0; p < NLD; p++) m_ways[p] = m_l[p].way;

  // ---------------------------------------------------------------- replay selection
  // A load that sleeps for the data of a store is sent as soon as that has been issued, and finds it when it gets there
  logic [NLQ-1:0]  lq_di;
  always_comb for (int i = 0; i < NLQ; i++) lq_di[i] = lq_st[i] == L_SQW && lq_cov[i] && sq_di[lq_wsq[i][SQL-1:0]];
  // a load or store whose translation was missing tries again when its walk has ended
  function automatic logic walked(input logic [2:0] k); return k[2] ? !(&wks_v) : !(|(wks_v & NDW'(4'd1 << k[1:0]))); endfunction
  logic            srp_v;
  sqid_t           srp_i;
  always_comb begin
    srp_v = 0; srp_i = '0;
    for (int k = NSQ-1; k >= 0; k--) if (sq_tw[SQL'(sq_head + sqid_t'(k))] && walked(sq_wk[SQL'(sq_head + sqid_t'(k))])) begin srp_v = 1; srp_i = sq_head + sqid_t'(k); end
  end

  // ---------------------------------------------------------------- pipeline
  typedef struct packed {
    logic v, rdv; logic [1:0] uns; logic rp, phys, vec, nul, bad;
    lqid_t lq; robid_t rob; preg_t pd; sqid_t sqt; logic [2:0] size; xlen_t a, x; logic [31:0] imm; xlen_t pc; logic [2:0] vk;      // x: index, already shifted
  } lp_t;
  lp_t [NLD-1:0] rq, rr, ag, m1;              // rq: picked to run again
  // A load that runs again has its address already, so it goes straight to the lookup if nothing else is about to enter that stage of
  // its pipe.  One that keeps bytes of its old destination does not: that register is looked up a stage earlier.
  logic [NLD-1:0]  rp_v, rp_d;                 // picked for this pipe; and goes straight on
  lqid_t [NLD-1:0] rp_i;
  always_comb begin
    logic [NLD-1:0][$clog2(NLD)-1:0] o; int n;
    // the oldest go to the pipes that are free in the next cycle, the others to those that are left
    n = 0; o = '0;
    for (int b = 0; b < 2; b++) for (int p = 0; p < NLD; p++) if (ag[p].v == 1'(b)) begin o[n] = $clog2(NLD)'(p); n = n + 1; end
    n = 0; rp_v = '0; rp_i = '0;
    for (int k = 0; k < NLQ; k++) begin
      lqid_t i;
      i = lq_head + lqid_t'(k);
      if (n < NLD && lq_v[i[LQL-1:0]] && (lq_st[i[LQL-1:0]] == L_RDY || lq_di[i[LQL-1:0]])) begin rp_v[o[n]] = 1; rp_i[o[n]] = i; n = n + 1; end
    end
    for (int p = 0; p < NLD; p++)
      rp_d[p] = rp_v[p] && !ag[p].v && !(lq_vec[rp_i[p][LQL-1:0]] && (lq_bm[rp_i[p][LQL-1:0]] | lq_fm[rp_i[p][LQL-1:0]]) != 16'hffff);
  end
  assign ld_block = {srp_v, rp_v & ~rp_d};
  typedef struct packed {logic v; sqid_t sq; robid_t rob; logic [2:0] size; xlen_t a; logic [31:0] imm; logic vec; stpair_t pr; logic [15:0] bm;} sp_t;
  // the address operation of a pair has the lower address and the size of both together
  wire [2:0] rs_size = rs.isv ? rl_sz[NLD] : 3'(rs.msize) + 3'(rs.pr != SP_NO);
  sp_t srr, sag, sm1, sm2;
  logic sm2_px; xlen_t sm2_a2, sm2_y;          // sm2_y: the second store of a pair

  function automatic logic dead(input robid_t r); return cf || (kill.valid && younger(r, kill.rob)); endfunction
  always_comb
    for (int p = 0; p < NLD; p++) begin
      logic [LQL-1:0] i;
      i = rp_i[p][LQL-1:0];
      rq[p] = '{rp_v[p] && !dead(lq_rob[i]) && !rst, lq_rdv[i], lq_uns[i], 1'b1, lq_phys[i], lq_vec[i], 1'b0, 1'b0, rp_i[p], lq_rob[i], lq_pd[i], lq_sqt[i],
                lq_size[i], lq_addr[i], 64'b0, 32'b0, lq_pc[i], 3'b0};
    end

  always_ff @(posedge clk) begin
    for (int p = 0; p < NLD; p++) begin
      rr[p] <= rq[p]; rr[p].v <= rq[p].v && !rp_d[p];
      if (rl_v[p]) ag[p] <= '{!dead(rl[p].rob) && !rst, rl[p].rdv && !rl[p].isv, {rl[p].fbox, rl[p].muns}, 1'b0, 1'b0, rl[p].isv, rl[p].isv && rl_bm[p] == 0, rl[p].isv && rl_bad[p], rl[p].lq, rl[p].rob, rl[p].pd, rl[p].sq,
                              rl[p].isv ? rl_sz[p] : 3'(rl[p].msize), rl_a[p], rl[p].isv ? 64'b0 : (rl[p].uw ? 64'(rl_x[p][31:0]) : rl_x[p]) << rl[p].ash, rl[p].imm, rl[p].pc, rl[p].isv ? rl[p].vk : 3'b0};
      else begin ag[p] <= rr[p]; ag[p].v <= rr[p].v && !dead(rr[p].rob) && !rst; end
      m1[p] <= ag[p];
      m1[p].v <= ag[p].v && !dead(ag[p].rob) && !rst;
      m1[p].a <= pm(ag[p].a + ag[p].x + {{32{ag[p].imm[31]}}, ag[p].imm}, ctx);
      if (rp_d[p]) m1[p] <= rq[p];
    end
    srr <= '{srp_v && !dead(sq_rob[srp_i[SQL-1:0]]) && !rst, srp_i, sq_rob[srp_i[SQL-1:0]], sq_size[srp_i[SQL-1:0]], sq_addr[srp_i[SQL-1:0]], 32'b0, sq_vec[srp_i[SQL-1:0]], sq_pr[srp_i[SQL-1:0]], sq_bm[srp_i[SQL-1:0]]};
    if (rs_v) sag <= '{!dead(rs.rob) && !rst, rs.sq, rs.rob, rs_size, rs_a, rs.imm, rs.isv, rs.pr, rs.isv ? rl_bm[NLD] : 16'((17'd1 << (5'd1 << rs_size)) - 17'd1)};
    else begin sag <= srr; sag.v <= srr.v && !dead(srr.rob) && !rst; end
    sm1 <= sag;
    sm1.v <= sag.v && !dead(sag.rob) && !rst;
    sm1.a <= sag_a;
    sm2 <= sm1; sm2.v <= s_ok && !rst; sm2.a <= s_pa; sm2_px <= s_px; sm2_a2 <= {s_line2, 6'b0}; sm2_y <= s_ea[1];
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
  logic  [TP-1:0][1:0] t_acc, t_sp;
  tlb #(.N(NDTLB), .NP(TP)) dtlb(.clk, .rst, .flush(tlb_flush), .flush_flt(cf), .fill_v(tlb_fill), .fill(tlb_e), .ctx({ns_ctx, {(TP-1){ctx}}}), .en(t_en), .va(t_va), .acc(t_acc),
    .hit(t_hit), .pf(t_pf), .pa(t_pa), .nc(t_nc), .span(t_sp));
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
  wire                   s_pr = sm1.pr != SP_NO;
  logic                  s_two;                // two addresses are known
  logic  [2:0]           s_one;                // size of one store
  xlen_t [1:0]           s_ea;                 // where each of the two goes, and whether it crosses a page
  logic  [1:0]           s_ex;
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
      if (t_pf[2*NLD] || prot(s_pa, 2'd1) || (t_nc[2*NLD] && misal(sm1.a, sm1.size - 3'(s_pr)))) begin s_flt = 1; s_pf = t_pf[2*NLD]; end
      else if (crosses(sm1.a, sm1.size) && ((s_px && (t_pf[2*NLD+1] || t_nc[2*NLD+1])) || prot({s_line2, 6'b0}, 2'd1))) begin
        s_flt = 1; s_pf = s_px && t_pf[2*NLD+1]; s_tval = {sm1.a[63:6] + 58'd1, 6'b0};
      end
      if (sm1.vec && (!is_ram(s_pa) || t_nc[2*NLD])) s_flt = 1;
      // both stores of a pair are marked as the first page is, so two pages that are not both cached memory take two stores
      if (s_pr && s_px && (t_nc[2*NLD] || !is_ram(s_pa) || !is_ram({s_line2, 6'b0}))) s_flt = 1;
    end
    s_ok = sm1.v && !s_tm && !s_flt && !dead(sm1.rob);
    // the places of a pair, the older store's first.  They touch at most two lines, and the second is the same for both
    s_two = s_pr && !s_tm && !s_flt; s_one = sm1.size - 3'(s_two);
    for (int k = 0; k < 2; k++) begin
      logic [12:0] o;
      o = {1'b0, sm1.a[11:0]} + (s_two && (sm1.pr == SP_DN) == (k == 0) ? 13'd1 << s_one : 13'd0);
      s_ea[k] = {o[12] ? s_line2[57:6] : s_pa[63:12], o[11:0]}; s_ex[k] = !o[12] && px(64'(o[11:0]), s_one);
    end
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
  assign pw_ack = pw_v && pw_l.hit && (!pw_we || pw_l.wr) && !dc_wr;
  assign pw_d = 64'(rd_d[NLD]);

  // ---------------------------------------------------------------- M1: load lookup
  // a store that crosses a page touches two unrelated physical ranges
  function automatic logic hits_store(input xlen_t a, input logic [2:0] sz, input xlen_t sa, input logic [2:0] ssz, input logic spx, input xlen_t sa2);
    return overlap(a, sz, sa, ssz) || (spx && overlap(a, sz, sa2, ssz));
  endfunction
  // loads that should wait for the address of an older store
  logic [NLD-1:0]  m_wall, m_wait;             // this load waits for one store and all before it; it waits
  logic [NLD-1:0][SQL-1:0] m_dist;             // this store, counted back from the load; otherwise only for it
  xlen_t [NLD-1:0] m_pc;
  logic [NLD-1:0]  wu_v, wu_hit;               // a load that waited is done waiting; it found a store to take data from
  logic            wt_v;                       // a load ran too early
  xlen_t           wt_pc;
  logic [SQL-1:0]  wt_dist;
  logic [NLQ-1:0]  lq_wok;                     // an older store wrote the load's place, and its address came while the load waited
  always_comb begin
    for (int p = 0; p < NLD; p++) begin
      m_pc[p] = m1[p].pc;
      wu_v[p] = m1[p].v && !dead(m1[p].rob) && m1[p].rp && lq_wtd[m1[p].lq[LQL-1:0]] && m_st[p] != L_ADW; wu_hit[p] = m_st[p] == L_SQW || m_fwd[p] || lq_wok[m1[p].lq[LQL-1:0]];
    end
    wt_v = 0; wt_pc = '0; wt_dist = '0;
    if (viol_v[0]) for (int i = 0; i < NLQ; i++) if (lq_v[i] && lq_rob[i] == viol_rob[0]) begin
      wt_v = 1; wt_pc = lq_pc[i];
      // of a pair, the store that it did collide with: which stores are a pair can change from one time to the next
      wt_dist = SQL'(lq_sqt[i] - sm2.sq - 1'b1) - SQL'(sm2.pr != SP_NO && overlap(lq_addr[i], lq_size[i], sm2_y, sm2.size - 3'd1));
    end
  end
  mem_dep_pred mem_dep(.clk, .rst, .pc(m_pc), .waits(m_wait), .wall(m_wall), .back(m_dist), .wu_v, .wu_hit, .wt_v, .wt_pc, .wt_dist);
  sqid_t           sq_unk;                     // oldest store without an address
  always_comb begin
    sq_unk = sq_tail;
    for (int k = NSQ-1; k >= 0; k--)
      if (sqid_t'(k) < sqid_t'(sq_tail - sq_head) && !sq_av[SQL'(sq_head + sqid_t'(k))]) sq_unk = sq_head + sqid_t'(k);
  end

  lst_t  [NLD-1:0] m_st;
  // A vector load is not made to wait for its old destination before it starts: most loads keep no byte of it.  One that
  // does keep some, and finds the register not written yet, sleeps in the queue until it is (L_OLDW) and runs again.
  logic  [NLD-1:0] m_or;                        // the old destination was ready a cycle ago, so it can be read a cycle from now
  always_ff @(posedge clk) m_or <= ao_r;
  always_comb for (int p = 0; p < NLD; p++) ao_p[p] = lq_old[ag[p].lq[LQL-1:0]];
  logic            ow_v;
  lqid_t           ow_i;
  always_comb begin
    ow_v = 0; ow_i = '0;
    for (int k = NLQ-1; k >= 0; k--) begin
      lqid_t i;
      i = lq_head + lqid_t'(k);
      if (lq_v[i[LQL-1:0]] && lq_st[i[LQL-1:0]] == L_OLDW) begin ow_v = 1; ow_i = i; end
    end
  end
  assign ow_p = lq_old[ow_i[LQL-1:0]];
  logic  [NLD-1:0] m_fwd, m_cov, m_miss;
  sqid_t [NLD-1:0] m_src;
  vreg_t [NLD-1:0] m_d;
  look_t [NLD-1:0] m_l;
  always_comb
    for (int p = 0; p < NLD; p++) begin
      logic found;
      xlen_t diff;
      sqid_t wd;
      wd = m1[p].sqt - sqid_t'(m_dist[p]) - 1'b1;
      found = 0; m_fwd[p] = 0; m_cov[p] = 0; m_src[p] = '0; m_miss[p] = 0; m_d[p] = '0; m_st[p] = L_DONE;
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
        else if (m_wait[p] && sqid_t'(m1[p].sqt - sq_head) <= sqid_t'(NSQ)
                 && (m_wall[p] ? sqid_t'(wd + 1'b1 - sq_head) <= sqid_t'(NSQ) && sqid_t'(wd + 1'b1 - sq_head) > sqid_t'(sq_unk - sq_head)
                               : sqid_t'(m1[p].sqt - sq_head) > sqid_t'(m_dist[p]) && !sq_av[wd[SQL-1:0]])) begin
          m_st[p] = L_ADW; m_src[p] = m_wall[p] ? wd + 1'b1 : wd;
        end
        else if (found) begin
          if (m_cov[p] && sq_dv[m_src[p][SQL-1:0]]) begin
            m_fwd[p] = 1; m_d[p] = sq_data[m_src[p][SQL-1:0]] >> {diff[3:0], 3'b0};
          end else m_st[p] = L_SQW;
        end else if (m_l[p].hit) m_d[p] = rd_d[p];
        else begin m_st[p] = L_MSW; m_miss[p] = 1; end
      end
      if (m_st[p] == L_DONE && m1[p].v && m1[p].vec && !m_flt[p] && !m1[p].bad && !m_or[p]
          && (lq_bm[m1[p].lq[LQL-1:0]] | lq_fm[m1[p].lq[LQL-1:0]]) != 16'hffff) m_st[p] = L_OLDW;
    end

  // ---------------------------------------------------------------- uncached accesses and atomics
  typedef enum logic [2:0] {IO_IDLE, IO_LD, IO_ST, IO_X, IO_NS} iost_t; // IO_X: load crossing a line; IO_NS: vector element
  iost_t iost;
  wire [LQL-1:0] lh = lq_head[LQL-1:0];
  wire [SQL-1:0] sh = sq_head[SQL-1:0];
  // not in the cycle in which it is interrupted: the device would see the load, and then see it again
  wire io_ld_ok = lq_v[lh] && lq_st[lh] == L_HEAD && lq_rob[lh] == rob_head && sq_head == lq_sqt[lh] && !cf && !irq_take;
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

  look_t dr_l, ns_l;
  // second line of an access that crosses a line boundary
  look_t dr_l2, x_l, x_l2;
  wire [57:0] dr_n2 = sq_line2[sh];
  wire [57:0] x_n1 = lq_addr[lh][63:6], x_n2 = lq_line2[lh];
  wire   dr_x = crosses(sq_addr[sh], sq_size[sh]);
  wire   x_go = iost == IO_X && x_l.hit && x_l2.hit && !dc_wr;
  vreg_t x_d;                                                       // 16 bytes, words 8 and up from the second line
  wire   dr_hit = dr_pend && !dr_io && !dr_nul && dr_l.wr && (!dr_x || dr_l2.wr) && !dc_wr;
  wire   dr_go  = dr_hit || (dr_pend && dr_nul) || (iost == IO_ST && io_ack);
  // Two committed stores in a row are written together if they fit into 16 bytes of one line: the port is that wide for vectors, and
  // when this queue is full it is nearly always writing
  wire [SQL-1:0] sn     = sh + 1'b1;
  wire           dr_dn  = sq_addr[sn][5:0] < sq_addr[sh][5:0];      // the younger one has the lower address
  wire [5:0]     dr_df  = dr_dn ? sq_addr[sh][5:0] - sq_addr[sn][5:0] : sq_addr[sn][5:0] - sq_addr[sh][5:0];
  wire           dr_two = sqid_t'(sq_cp - sq_head) > 1 && !dr_io && !dr_nul && !dr_x
                          && !sq_unc[sn] && sq_bm[sn] != 0 && !crosses(sq_addr[sn], sq_size[sn]) && sq_addr[sn][63:6] == sq_addr[sh][63:6]
                          && 7'(dr_df) + (7'd1 << (dr_dn ? sq_size[sh] : sq_size[sn])) <= 7'd16;
  vreg_t         dr_d;
  logic  [15:0]  dr_bm;
  always_comb begin
    logic [15:0] m; vreg_t d;
    dr_bm = dr_two && dr_dn ? sq_bm[sh] << dr_df[3:0] : sq_bm[sh];
    dr_d  = dr_two && dr_dn ? sq_data[sh] << {dr_df[3:0], 3'b0} : sq_data[sh];
    m = !dr_two ? '0 : dr_dn ? sq_bm[sn] : sq_bm[sn] << dr_df[3:0];           // the younger one wins
    d = dr_dn ? sq_data[sn] : sq_data[sn] << {dr_df[3:0], 3'b0};
    for (int b = 0; b < 16; b++) if (m[b]) begin dr_bm[b] = 1; dr_d[8*b +: 8] = d[8*b +: 8]; end
  end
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
  wire ns_bad  = ns_pf || (ns_unc && ns_mis) || (ns_pa & ((64'd1 << ns_size) - 64'd1)) != 0 || !(is_ram(ns_pa) || ns_dev || (ns_hv && is_dev(ns_pa))) || (t_nc[2*NLD+2] && !ns_unc && !ns_mgmt)
                 || !pmp_ok(ns_pa, ns_ctx.prv, ns_isld ? 2'd0 : 2'd1, pmpcfg, pmpaddr) || (ns_hx && !pmp_ok(ns_pa, ns_ctx.prv, 2'd2, pmpcfg, pmpaddr));
  wire ns_ok   = ns_op == S_VLD ? ns_l.hit : ns_l.wr;         // LR asks for the right to write, as SC will need it
  wire ns_scok = resv_v && resv == ns_pa[63:3];
  // cache-block management: write the line back from L1, drop it, then do the same in L2 and wait until memory has it
  typedef enum logic [1:0] {CB_L1, CB_SEND, CB_WAIT} cbst_t;
  cbst_t cbst;
  logic  cb_pend, cb_go;
  always_comb begin cb_pend = 0; for (int m = 0; m < NMSHR; m++) if (ms_v[m] && ms_line[m] == ns_pa[63:6]) cb_pend = 1; end
  assign cb_go = ns_r && !ns_bad && ns_mgmt && !ns_dev && cbst == CB_L1 && sq_idle && !fill_go && !pr_go && !cb_pend && !dc_busy;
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
                    ns_r && !ns_bad && sq_idle && !dc_wr && (ns_ok || (ns_op == S_SC && !ns_scok));
  always_comb begin
    xlen_t a, b;
    ns_old = ext(ns_unc ? io_rd : 64'(rd_d[NLD+1]), ns_size, 2'b0);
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
    else if (pr_go && ps_inv && resv[60:3] == ps_line) resv_v <= 0;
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
    // together with the ordering check; the second store of a pair has the next number
    sta_v[0] = sm2.v && !dead(sm2.rob); sta_v[1] = sta_v[0] && sm2.pr != SP_NO; sta_rob = {sm2.rob + 1'b1, sm2.rob};
    // a pair that faults is done again as two stores, which finds out whose fault it is
    lx_v[NLD] = sm1.v && s_flt && !sm1.vec && !s_pr && !dead(sm1.rob); mbn_v[NLD] = sm1.v && s_flt && (sm1.vec || s_pr) && !dead(sm1.rob); mbn_rob[NLD] = sm1.rob; lx_rob[NLD] = sm1.rob; lx_tval[NLD] = s_tval; lx_pf[NLD] = s_pf;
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
  logic        pi_v;                            // a line was given up in the previous cycle: loads that ran early read it too soon
  logic [57:0] pi_line;
  always_ff @(posedge clk) begin pi_v <= pr_go && ps_inv && !rst; pi_line <= ps_line; end
  logic [2:0]  nc_s;
  wire         ns_zero = ns_op == S_CBO;
  wire         pw_wr = pw_we && pw_ack;         // the walker sets accessed/dirty bits: the model's memory follows
  always_ff @(posedge clk) begin
    vs_v <= ((ns_we && ns_op == S_VST) || (iost == IO_NS && io_ack && io_we) || pw_wr) && !rst;
    vs_a <= pw_wr ? pw_pa : ns_pa; vs_d <= pw_wr ? pw_wd : ns_wd; vs_s <= pw_wr ? 2'd3 : ns_size;
  end
  always_ff @(posedge clk) begin nc_v <= ns_we && !rst; nc_a <= ns_zero ? {ns_pa[63:6], 6'b0} : ns_pa; nc_s <= ns_zero ? 3'd6 : 3'(ns_size); end
  always_comb begin
    // all of them, not only the oldest: that one may commit in this very cycle.  At the head a load is in order: its value counts
    for (int i = 0; i < NLQ; i++) begin
      lost_rob[i] = lq_rob[i];
      lost_v[i] = pi_v && lq_v[i] && lq_st[i] == L_DONE && lq_rob[i] != rob_head && (lq_addr[i][63:6] == pi_line || (crosses(lq_addr[i], lq_size[i]) && lq_line2[i] == pi_line));
    end
    viol_v = '0; viol_rob = '0; mw = '{(dr_hit || ns_we), ns_we, ns_we && ns_zero, !ns_we && dr_x, !ns_we && dr_two, dcw_a, dr_n2, dcw_d, dcw_bm, pw_wr, pw_pa, pw_wd};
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

  always_ff @(posedge clk) begin
    for (int i = 0; i < NLQ; i++)
      if (lq_st[i] == L_ADW && sm2.v && sm2.bm != 0 && younger(lq_rob[i], sm2.rob)
          && hits_store(lq_addr[i], lq_size[i], sm2.a, sm2.size, sm2_px, sm2_a2)) lq_wok[i] <= 1;
    if (al_go) for (int d = 0; d < DW; d++) if (al_v[d] && al[d].fu == FU_LD) lq_wok[al[d].lq[LQL-1:0]] <= 0;
  end

  // ---------------------------------------------------------------- stride prefetcher, trained by first-time loads
  logic [NLD-1:0] pt_v;
  always_comb for (int p = 0; p < NLD; p++) pt_v[p] = m1[p].v && !m1[p].rp && !m_tm[p] && !m_flt[p] && is_ram(m_pa[p]) && !m_unc[p];
  logic [NLD-1:0][2:0] m_vk;
  always_comb for (int p = 0; p < NLD; p++) m_vk[p] = m1[p].vk;
  wire            pf_go = pf_v && (pf_l.hit || ma_got[NLD+4]);
  stride_prefetch prefetch(.clk, .rst, .nopf, .v(pt_v), .miss(m_miss), .pc(m_pc), .pa(m_pa), .vk(m_vk), .span(t_sp[NLD-1:0]),
    .pf_v, .pf_line(pfl), .pf_span(pfs), .pf_go, .pf_hit(pf_l.hit));

  // ---------------------------------------------------------------- requests to L2
  logic           ms_any;                    // a miss register is free
  always_comb begin ms_any = 0; for (int m = 0; m < NMSHR; m++) if (!ms_v[m]) ms_any = 1; end
  logic [MSL-1:0] sendi;
  logic           sendv;
  always_comb begin
    sendv = 0; sendi = '0;
    for (int m = NMSHR-1; m >= 0; m--) if (ms_v[m] && !ms_sent[m]) begin sendv = 1; sendi = MSL'(m); end
    l2_we = !wq_empty; l2_v = l2_we || l2_fl || sendv; l2_id = l2_we ? wq_id : 6'(sendi); l2_wk = wq_k; l2_m = !l2_we && !l2_fl && ms_m[sendi];
    l2_line = l2_we ? wq_line : l2_fl ? ns_pa[63:6] : ms_line[sendi]; l2_wd = wq_d; l2_sp = ms_sp[sendi];
  end
  // miss allocation: loads, then the store buffer, an atomic, and prefetches, the last of them for a later store
  logic [NLD+5:0]          ma_want, ma_got, ma_new, ma_m;      // it asks; it has a miss register; a new one; to write the line
  logic [NLD+5:0][57:0]    ma_line;
  logic [NLD+5:0][1:0]     ma_sp;
  logic [NLD+5:0][MSL-1:0] ma_id;
  always_comb begin
    logic         mv [NMSHR];
    logic [57:0]  ml [NMSHR];
    logic [6:0]   nfree;
    ma_want = '0; ma_got = '0; ma_new = '0; ma_m = '0; ma_line = '0; ma_sp = '0; ma_id = '0;
    for (int m = 0; m < NMSHR; m++) begin mv[m] = ms_v[m]; ml[m] = ms_line[m]; end
    for (int r = 0; r < NLD + 6; r++) begin
      logic want; logic [57:0] ln; logic [1:0] sp;
      want = 0; ln = '0; sp = 2'd0;
      ma_m[r] = r == NLD || (r == NLD + 1 && ns_op != S_VLD) || (r == NLD + 3 && pw_we) || r == NLD + 5;
      if (r < NLD) begin want = m1[r].v && m_miss[r] && !dead(m1[r].rob); ln = m_pa[r][63:6]; sp = m1[r].phys ? lq_sp[m1[r].lq[LQL-1:0]] : t_sp[r]; end
      else if (r == NLD)     begin want = dr_pend && !dr_io && (!dr_l.wr || (dr_x && !dr_l2.wr)); ln = dr_l.wr ? dr_n2 : sq_addr[sh][63:6]; sp = sq_sp[sh]; end
      else if (r == NLD + 1) begin want = ns_r && !ns_bad && !ns_mgmt && !ns_unc && sq_idle && !ns_ok && !(ns_op == S_SC && !ns_scok); ln = ns_pa[63:6]; sp = t_sp[2*NLD+2]; end
      else if (r == NLD + 2) begin want = iost == IO_X && !(x_l.hit && x_l2.hit); ln = x_l.hit ? x_n2 : x_n1; end
      else if (r == NLD + 3) begin want = pw_v && !(pw_we ? pw_l.wr : pw_l.hit); ln = pw_pa[63:6]; end
      else begin
        nfree = 0;
        for (int m = 0; m < NMSHR; m++) nfree += 7'(!mv[m]);
        if (r == NLD + 4) begin want = pf_v && nfree > 4 && !pf_l.hit && !(ns_v && ns_op == S_CBO); ln = pfl; sp = pfs; end
        else begin want = wl_c && !wl_l.wr && nfree > 4 && !(ns_v && ns_op == S_CBO); ln = sq_addr[wl_e][63:6]; sp = sq_sp[wl_e]; end
      end
      ma_want[r] = want; ma_line[r] = ln; ma_sp[r] = sp;
      if (want) begin
        for (int m = 0; m < NMSHR; m++) if (mv[m] && ml[m] == ln) begin ma_got[r] = 1; ma_id[r] = MSL'(m); end
        if (!ma_got[r]) for (int m = 0; m < NMSHR; m++) if (!ma_got[r] && !mv[m]) begin
          ma_got[r] = 1; ma_new[r] = 1; ma_id[r] = MSL'(m); mv[m] = 1; ml[m] = ln;
        end
      end
    end
  end

  always_ff @(posedge clk) begin
    ev_dmiss <= 0; ev_pf <= 0; ev_fwd <= m1[0].v && m_fwd[0];
    if (rst) begin
      for (int i = 0; i < NLQ; i++) lq_v[i] <= 0;
      for (int i = 0; i < NSQ; i++) begin sq_av[i] <= 0; sq_dv[i] <= 0; sq_di[i] <= 0; sq_tw[i] <= 0; end
      for (int i = 0; i < NMSHR; i++) begin ms_v[i] <= 0; ms_sent[i] <= 0; ms_m[i] <= 0; end
      lq_head <= 0; sq_head <= 0; sq_cp <= 0; wl_i <= 0;
    end else begin
      // sleeping loads wake
      for (int i = 0; i < NLQ; i++) begin
        case (lq_st[i])
          L_SQW: if (sqid_t'(lq_wsq[i] - sq_head) >= sqid_t'(NSQ) || lq_di[i]) lq_st[i] <= L_RDY;
          L_ADW: if (lq_wall[i] ? sqid_t'(lq_wsq[i] - sq_head) > sqid_t'(NSQ) || sqid_t'(lq_wsq[i] - sq_head) <= sqid_t'(sq_unk - sq_head)
                                : sqid_t'(lq_wsq[i] - sq_head) >= sqid_t'(NSQ) || sq_av[lq_wsq[i][SQL-1:0]]) lq_st[i] <= L_RDY;
          L_MSW: if (!ms_v[lq_ms[i]] || ms_line[lq_ms[i]] != lq_addr[i][63:6] || (fill_go && f_id == lq_ms[i])) lq_st[i] <= L_RDY;
          L_TLBW: if (walked(lq_wk[i])) lq_st[i] <= L_RDY;
          L_FULL: if (ms_any) lq_st[i] <= L_RDY;
          default: ;
        endcase
        if (kill.valid && younger(lq_rob[i], kill.rob)) lq_v[i] <= 0;
      end
      if (ow_v && ow_r) lq_st[ow_i[LQL-1:0]] <= L_RDY;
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
          lq_addr[i] <= m_tm[p] ? m1[p].a : m_pa[p]; lq_phys[i] <= !m_tm[p]; lq_unc[i] <= m_unc[p]; if (!m1[p].phys) begin lq_line2[i] <= m_line2[p]; lq_sp[i] <= t_sp[p]; end
          lq_wk[i] <= tw[p]; lq_st[i] <= m_st[p]; lq_fwd[i] <= m_fwd[p]; lq_src[i] <= m_src[p];
          lq_wsq[i] <= m_src[p]; lq_cov[i] <= m_cov[p]; lq_wall[i] <= m_wall[p];
          lq_wtd[i] <= m_st[p] == L_ADW;
        end
      if (wb_v[NLD]) lq_st[lh] <= L_DONE;

      // store address and data
      if (srp_v) sq_tw[srp_i[SQL-1:0]] <= 0;
      // before the update from sm1: that entry's sq_rob is still the previous owner's
      if (kill.valid) for (int i = 0; i < NSQ; i++) if (younger(sq_rob[i], kill.rob)) sq_tw[i] <= 0;
      // the address of a store, or those of a pair.  One that has to wait for its translation is kept whole in the first entry
      if (sm1.v && !dead(sm1.rob)) for (int k = 0; k < 2; k++) if (k == 0 || s_two) begin
        logic [SQL-1:0] q;
        q = sm1.sq[SQL-1:0] + SQL'(k);
        sq_av[q] <= s_ok; sq_addr[q] <= s_tm ? sm1.a : s_ea[k]; sq_size[q] <= s_one; sq_line2[q] <= s_line2; sq_px[q] <= s_ex[k];
        sq_bm[q] <= s_two ? 16'((17'd1 << (5'd1 << s_one)) - 17'd1) : sm1.bm; sq_vec[q] <= sm1.vec; sq_rob[q] <= sm1.rob;
        sq_unc[q] <= t_nc[2*NLD] || s_pa < RAMBASE; sq_sp[q] <= t_sp[2*NLD]; sq_pr[q] <= sm1.pr; sq_tw[q] <= s_tm; sq_wk[q] <= tw[NLD];
      end
      if (cf) for (int i = 0; i < NSQ; i++) sq_tw[i] <= 0;
      for (int k = 0; k < NSTD; k++) if (sd_v[k]) begin sq_data[sd_sq[k][SQL-1:0]] <= sd_d[k]; sq_dv[sd_sq[k][SQL-1:0]] <= 1; end
      for (int k = 0; k < NSTD; k++) if (si_v[k]) sq_di[si_sq[k][SQL-1:0]] <= 1;

      // allocation
      if (al_go) for (int d = 0; d < DW; d++) if (al_v[d]) begin
        logic [LQL-1:0] i;
        i = al[d].lq[LQL-1:0];
        if (al[d].fu == FU_LD) begin
          lq_v[i] <= 1; lq_st[i] <= L_ISSQ; lq_pc[i] <= al[d].pc; lq_size[i] <= 3'(al[d].msize); lq_vec[i] <= al[d].isv; lq_old[i] <= al[d].ps3; lq_uns[i] <= {al[d].fbox, al[d].muns};
          lq_rdv[i] <= al[d].rdv && !al[d].isv; lq_pd[i] <= al[d].pd; lq_rob[i] <= al[d].rob; lq_sqt[i] <= al[d].sq; lq_fwd[i] <= 0; lq_phys[i] <= 0;
        end
        if (al[d].fu == FU_ST) begin
          sq_av[al[d].sq[SQL-1:0]] <= 0; sq_dv[al[d].sq[SQL-1:0]] <= 0; sq_di[al[d].sq[SQL-1:0]] <= 0; sq_tw[al[d].sq[SQL-1:0]] <= 0;
        end
      end

      // commit
      for (int k = 0; k < CW; k++) if (4'(k) < cm_ld) lq_v[LQL'(lq_head + lqid_t'(k))] <= 0;
      lq_head <= lq_head + lqid_t'(cm_ld);
      sq_cp   <= sq_cp + sqid_t'(cm_st);
      if (cf) begin for (int i = 0; i < NLQ; i++) lq_v[i] <= 0; end

      // stores and atomics write the cache
      if (dr_go) sq_head <= sq_head + (dr_two ? sqid_t'(2) : sqid_t'(1));
      // line returned from L2
      if (l2_v && l2_rdy && !l2_we && !l2_fl) ms_sent[sendi] <= 1;
      if (fill_go) ms_v[f_id] <= 0;

      // ---- miss allocation
      for (int r = 0; r < NLD + 6; r++) if (ma_want[r]) begin
        if (ma_got[r] && ma_m[r]) ms_m[ma_id[r]] <= 1;
        if (ma_new[r]) begin
          ms_v[ma_id[r]] <= 1; ms_line[ma_id[r]] <= ma_line[r]; ms_sp[ma_id[r]] <= ma_sp[r]; ms_sent[ma_id[r]] <= 0; ms_m[ma_id[r]] <= ma_m[r];
          if (r <= NLD) ev_dmiss <= 1; else if (r >= NLD + 4) ev_pf <= 1;          // a store's early line counts as a prefetch
        end
      end
      for (int r = 0; r < NLD; r++) if (ma_want[r]) begin
        lq_ms[m1[r].lq[LQL-1:0]] <= ma_id[r];
        if (!ma_got[r]) lq_st[m1[r].lq[LQL-1:0]] <= L_FULL;
        else if (fill_go && f_id == ma_id[r]) lq_st[m1[r].lq[LQL-1:0]] <= L_RDY;    // the line is arriving right now: look again
      end
      // the walk goes on once this store's line is here or on its way.  It starts again where stores remain when the oldest
      // store has passed it or a recovery has taken its store away.
      if (wl_d > wl_n) wl_i <= wl_d[SQL] ? sq_head : sq_tail;
      else if (wl_skip || (wl_c && (wl_l.wr || ma_got[NLD+5]))) wl_i <= wl_i + 1;
    end
  end
  // the address operation of a pair of stores counts on the second one having the next queue entry and the next place in the reorder buffer
  for (genvar d = 0; d < DW - 1; d++) begin : g_pair
    pair_next: assert property (@(posedge clk) disable iff (rst) al_go && al_v[d] && al[d].pr inside {SP_UP, SP_DN}
      |-> al_v[d+1] && al[d+1].pr == SP_2ND && al[d+1].sq == sqid_t'(al[d].sq + 1'b1) && al[d+1].rob == robid_t'(al[d].rob + 1'b1));
  end
endmodule
