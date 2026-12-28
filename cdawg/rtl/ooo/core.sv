// core.sv - CDAWG out-of-order core: connects the clusters; operand read, execution pipes, serial unit and commit
//   fetch F2 F3 | IB/decode | rename+dispatch | select | operand read | execute | ... | commit
// Explicit renaming onto one physical register file.  Every branch takes a checkpoint of the
// rename map, so a misprediction recovers in one cycle, before the branch reaches commit.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module core import ooo_pkg::*; import cvw::*; (
  input  logic               clk, rst,
  input  logic [63:0]        reset_pc,
  input  logic [HTL-1:0]     hartid,
  input  logic               nopf,            // switch off the data prefetcher
  input  logic               mtip, msip, meip, seip,
  input  logic [63:0]        mtime,
  // I-cache to L2
  output logic               i_v,
  output logic [57:0]        i_line,
  output logic [1:0]         i_id,
  input  logic               i_rdy, ir_v,
  input  logic [1:0]         ir_id,
  input  logic [511:0]       ir_d,
  // D-cache to L2
  output logic               d_v, d_we,
  output logic [57:0]        d_line,
  output logic [511:0]       d_wd,
  output logic [5:0]         d_id,
  output logic               d_fl, d_inv, d_m,
  output logic [1:0]         d_sp,
  output wbk_t               d_wk,
  input  logic               d_fdone,
  input  logic               d_rdy, dr_v,
  input  l1r_t               dr,
  output logic               dr_rdy,
  // uncached
  output logic               io_v, io_we,
  output logic [63:0]        io_addr, io_wd,
  output logic [1:0]         io_size,
  input  logic               io_ack,
  input  logic [63:0]        io_rd,
  // commit trace for lock-step checking
  output logic [CW-1:0]      tr_v, tr_rdv, tr_sync,
  output logic [CW-1:0][63:0] tr_pc, tr_wd,
  output logic [CW-1:0][31:0] tr_instr,
  output logic [CW-1:0][5:0] tr_rd,
  output logic               tr_trap, tr_int,
  output logic [4:0]         tr_cause,
  output logic [63:0]        tr_tval,
  output logic [63:0]        tr_vsatp, tr_hgatp,
  output logic               tr_virt, tr_dvirt,
  output logic [1:0]         tr_dpmm,
  output logic [63:0]        tr_satp,         // translation state the committing instructions ran under
  output logic [1:0]         tr_prv, tr_dprv,
  input  logic               vund,            // vector: leave agnostic elements undisturbed
  output logic [CW-1:0]      tr_vs,           // a piece of a fast vector store: address, second line, data, bytes
  output logic [CW-1:0][63:0] tr_vsl, tr_vsp,
  output logic [CW-1:0][127:0] tr_vsq,
  output logic [CW-1:0][15:0] tr_vsm,
  output logic               tr_vst,          // vector element store
  output logic [63:0]        tr_vsa, tr_vsd,
  output logic [1:0]         tr_vss,
  output memw_t              mw,              // writes of the data cache
  output logic [3:0]         td_n,            // for the stall breakdown: instructions dispatched, and why slots were lost
  output logic [3:0]         td_why,
  output logic [3:0]         td_c,            // committed: like td_n, each piece of a vector instruction counts
  output logic [3:0]         td_el,           // committed instructions that never issued
  output logic [15:0]        ev
);
  // ------------------------------------------------------------------ flush controls
  redir_kill_t  kill;                      // registered branch misprediction
  redir_t       brd;                       // its front-end part
  ckid_t        brd_ck;
  logic         cf;                        // registered commit flush
  redir_t       cfd;
  redir_t       fe_redir;
  assign fe_redir = cf ? cfd : brd;

  // ------------------------------------------------------------------ front end and decode
  fbe_t [DW-1:0]  ibo;
  logic [DW-1:0]  ibv;
  logic [DWL-1:0] ibpop;
  ftqid_t         ftq_head;
  train_t [1:0]   train;
  logic           ic_inval;
  logic [63:0]    i_addr;
  assign i_line = i_addr[63:6];
  // translation
  vctx_t          ictx, dctx;
  logic [63:0]    satp;
  logic [1:0]     prv;
  pmpcfg_t        pmpcfg;
  pmpaddr_t       pmpaddr;
  tlbf_t          tlb_flush;
  logic           ic_wait;
  logic           satp_wr, satp_mch, iw_v, dw_v, iw_fill, dw_fill, pw_v, pw_ack;
  xlen_t          iw_va, dw_va, pw_pa, pw_d;
  tlbe_t          tlb_e;
  logic           rw_v, rw_done, rw_ok, pw_we;   // page-table walk for a fault at the head
  logic [1:0]     rw_acc;
  xlen_t          pw_wd;
  vctx_t          hctx, rw_ctx;
  xlen_t          vsatp, hgatp, rw_gpa, fgpa;           // fgpa, fimp: what the walk said about the fault at the head
  logic [1:0]     rw_res, rw_imp, fimp;
  logic           virt, dw_ns, dot_en;
  logic [1:0]     dw_id;
  logic [NDW-1:0] dw_busy, dw_bns;
  logic [NDW-1:0][46:0] dw_vpn;
  assign rw_ok = rw_res == 2'd0;
  ptw ptw(.clk, .rst, .flush(tlb_flush), .kill(satp_wr), .pmpcfg, .pmpaddr, .ireq_v(iw_v), .dreq_v(dw_v), .ireq_va(iw_va), .dreq_va(dw_va),
          .ireq_ctx(ictx), .dreq_ctx(dw_ns ? ns_ctx : dctx), .dreq_id(dw_id), .dreq_ns(dw_ns), .dbusy(dw_busy), .dns(dw_bns), .dvpn(dw_vpn), .ifill(iw_fill), .dfill(dw_fill), .fill(tlb_e),
          .m_v(pw_v), .m_pa(pw_pa), .m_ack(pw_ack), .m_d(pw_d), .m_we(pw_we), .m_wd(pw_wd), .rv(rw_v), .rva(cr[0].tval), .racc(rw_acc), .rctx(rw_ctx),
          .rdone(rw_done), .rres(rw_res), .rgpa(rw_gpa), .rimp(rw_imp));
  always_ff @(posedge clk) if (rst || cf) begin
    tr_satp <= satp; tr_vsatp <= vsatp; tr_hgatp <= hgatp; tr_prv <= prv; tr_dprv <= dctx.prv; tr_virt <= virt; tr_dvirt <= dctx.v; tr_dpmm <= dctx.pmm;
  end
  frontend fe(.clk, .rst, .reset_pc, .redir(fe_redir), .ftq_head, .train, .ib_out(ibo), .ib_v(ibv), .ib_pop(ibpop),
              .inval(ic_inval), .req_v(i_v), .req_addr(i_addr), .req_id(i_id), .req_rdy(i_rdy), .rsp_v(ir_v), .rsp_id(ir_id),
              .rsp_data(ir_d), .ctx(ictx), .pmpcfg, .pmpaddr, .tlb_flush, .tlb_fflt(cf), .tlb_fill(iw_fill), .tlb_e,
              .walk_v(iw_v), .walk_va(iw_va), .ic_wait, .ev_icmiss(ev[0]), .ev_f3redir(ev[1]));

  uop_t [DW-1:0]  dq;
  logic [DW-1:0]  dqv;
  logic           ren_go;
  logic [1:0]     fs, vs;
  logic [2:0]     frm;
  logic [6:0]     vstart;
  logic [8:0]     avt, ck_vt;                // {vill, vtype}: committed; at the branch being recovered
  logic           vser;                      // an operation gave up: run its instruction serially
  logic           solo;                      // a pair of stores faulted: run them one by one
  need_t          need;
  decode_stage dec(.clk, .rst, .flush(fe_redir.valid), .vt_rec(cf ? avt : ck_vt), .ibo, .ibv, .ibpop, .fs, .vs, .frm, .vstart, .dot_en, .vund, .vser, .solo, .ren_go, .dqv, .dq, .need);

  // ------------------------------------------------------------------ rename state
  lqid_t          lq_tail, lq_head;
  sqid_t          sq_tail, sq_head, sq_cp;
  logic [2*NPR-1:0] prdy;                  // register has its value; upper half: vector registers
  uop_t [DW-1:0]  ru;
  logic           regs_ok, ck_ok, xr_ok;
  logic [DW-1:0]  rk;                      // constants, written to their registers at rename
  logic [NKC-1:0] kc_v;  preg_t [NKC-1:0] kc_p;  xlen_t [NKC-1:0] kc_d;
  preg_t [NAR-1:0] amt;
  // reorder buffer: its CW oldest instructions, the first of them being the one at the head
  robid_t         rob_head, rob_tail;
  robid_t [DW-1:0] rid;                    // numbers of the group being renamed
  logic           rob_ok, rob_gok;         // room for it; in groups, whatever the log has
  logic [CW-1:0]  cwv;
  uop_t [CW-1:0]  cw;
  rstat_t [CW-1:0] cr;
  logic [CW-1:0]  cv;                      // committing
  logic [3:0]     nc, nbr;
  logic [1:0]     bq_v;  ckid_t [1:0] bq_ck;     // branches that execute, which only the first two pipes do; their checkpoints
  logic           vn_ok, cp_v;  logic [4:0] cp_r;  logic [VPL-1:0] cp_d;     // vector registers with several names, for the serial unit
  rename ren(.clk, .rst, .dqv, .dq, .need, .rid, .ru, .rk, .kc_v, .kc_p, .kc_d, .ren_go, .regs_ok, .ck_ok, .xr_ok, .lq_tail, .sq_tail, .cf, .kill, .brd_ck, .bq_v, .bq_ck, .ck_vt, .lq_head, .sq_cp, .cv, .cw, .amt,
             .rob_empty(rob_head == rob_tail), .vn_ok, .cp_v, .cp_r, .cp_d);

  logic           iqi_rdy, iqm_rdy, iqs_rdy, iqf_rdy, iqv_rdy;
  // the serial unit changes registers in place, so later vector instructions wait at rename until it is done
  logic           sv_v, vecw, sv_cm;       // sv_cm: it commits
  robid_t         sv_rob;
  always_comb begin vecw = 0; for (int i = 0; i < DW; i++) if (dqv[i] && (dq[i].isv || isser(dq[i]))) vecw = 1; end
  wire            lq_ok = lqid_t'(lq_tail - lq_head) <= lqid_t'(NLQ) - lqid_t'(need.ld);
  wire            sq_ok = sqid_t'(sq_tail - sq_head) <= sqid_t'(NSQ) - sqid_t'(need.st);
  assign ren_go = |dqv && !cf && !(sv_v && vecw) && vn_ok && iqv_rdy && regs_ok && ck_ok && !kill.valid && !brd.valid && rob_ok
                  && lq_ok && sq_ok
                  && iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy;

  // ------------------------------------------------------------------ wakeup and issue
  localparam int NI = NALU + 1;            // integer ports: the ALUs (0 and 1 also resolve branches), then the multiplier and the divider
  localparam int NWX = NALU + 1 + 1 + (NLD + 1) + NFP + 1 + 1;
  localparam int NWS = NWX + NVX;          // ports that can wake scalar registers come first
  localparam int NW = NWS + NVX + NLD + 1 + 1;
  logic  [NW-1:0]       wk_v;
  logic  [NLD-1:0]      sp_v, sp_bad;
  preg_t [NLD-1:0]      sp_p, sp_bp;
  preg_t [NW-1:0]       wk_p;
  logic  [DW-1:0]       ev_i, ev_m, ev_s, ev_f, ev_v;
  logic  [DW-1:0][NSRC-1:0] er, em, es;
  logic [(1 << VKL)-1:0] vk_need;         // by pc: the last vector load here kept bytes of its old destination
  function automatic logic [VKL-1:0] vk_h(input xlen_t pc); return pc[VKL:1] ^ pc[2*VKL:VKL+1]; endfunction
  preg_t [DW-1:0][NSRC-1:0] rs_t;
  logic  [DW-1:0][NVX-1:0] ep_v;
  logic  [DW-1:0][NFP:0]  ep_f;
  logic  [DW-1:0][NI-1:0] ep_i;
  logic  [DW-1:0][NLD:0]  ep_m;
  logic  [DW-1:0][NSTD-1:0] ep_s;
  uop_t  [DW-1:0]       um, us;
  always_comb
    for (int i = 0; i < DW; i++) begin
      rs_t[i] = {ru[i].ps5, ru[i].ps4, ru[i].ps3, ru[i].ps2, ru[i].ps1};
      for (int k = 0; k < NSRC; k++) begin
        er[i][k] = prdy[rs_t[i][k]];
        for (int w = 0; w < NW; w++) if (wk_v[w] && wk_p[w] == rs_t[i][k]) er[i][k] = 1;
        // a register allocated earlier in this group cannot be ready, unless its value is written now
        for (int j = 0; j < i; j++) if (dqv[j] && ru[j].rdv && !ru[j].mv && ru[j].pd == rs_t[i][k]) er[i][k] = rk[j];
      end
      ev_i[i] = ren_go && dqv[i] && ru[i].fu inside {FU_ALU, FU_BR, FU_MUL, FU_DIV};
      ev_m[i] = ren_go && dqv[i] && ru[i].fu inside {FU_LD, FU_ST} && ru[i].pr != SP_2ND;
      ev_s[i] = ren_go && dqv[i] && ru[i].fu == FU_ST;
      ep_i[i] = ru[i].fu == FU_BR ? NI'(3) : ru[i].fu inside {FU_MUL, FU_DIV} ? NI'(1 << NALU) : NI'((1 << NALU) - 1);
      ep_m[i] = ru[i].fu == FU_ST ? (NLD+1)'(1 << NLD) : (NLD+1)'((1 << NLD) - 1);
      ep_s[i] = '1;
      ev_f[i] = ren_go && dqv[i] && ru[i].fu inside {FU_FP, FU_FDIV};
      ep_f[i] = ru[i].fu == FU_FDIV ? (NFP+1)'(1 << NFP) : (NFP+1)'((1 << NFP) - 1);
      um[i] = ru[i]; um[i].ps2 = '0;                          // the address half of a memory operation
      us[i] = ru[i]; us[i].ps1 = ru[i].ps2; us[i].ps2 = '0;   // the data half of a store
      em[i] = er[i]; em[i][1] = 1; es[i] = '1; es[i][0] = er[i][1];
      // a vector load starts without its old destination unless the last load at its place kept bytes of it; the load queue
      // holds one that does and was not expected to
      if (ru[i].fu == FU_LD && ru[i].isv && !vk_need[vk_h(ru[i].pc)]) em[i][2] = 1;
      ev_v[i] = ren_go && dqv[i] && ru[i].fu == FU_V;
      ep_v[i] = ru[i].op == 6'(VO_ALU) ? NVX'((1 << NVX) - 1) : ru[i].op == 6'(VO_FRED) ? NVX'(1) : ru[i].op == 6'(VO_FP) ? NVX'((1 << NVFP) - 1)
                : ru[i].op == 6'(VO_MUL) ? NVX'(((1 << NVMU) - 1) << (NVX - NVMU)) : NVX'(1 << (NVX-1));
    end

  // each scheduler is offered the oldest instructions of its kind, waiting or just renamed, and takes those it has room for
  function automatic logic [DW-1:0] fit(input logic [DW-1:0] v, input logic [7:0] room);
    logic [7:0] n;
    n = room; fit = '0;
    for (int e = 0; e < DW; e++) if (v[e] && n != 0) begin fit[e] = 1; n = n - 1; end
  endfunction
  logic [DW-1:0]    bi_v, bi_t, bm_v, bm_t, bs_v, bs_t, bf_v, bf_t, bv_v, bv_t;
  uop_t [DW-1:0]    bi_u, bm_u, bs_u, bf_u, bv_u;
  logic [DW-1:0][NSRC-1:0] bi_r, bm_r, bs_r, bf_r, bv_r;
  logic [DW-1:0][NI-1:0]   bi_p;
  logic [DW-1:0][NLD:0]    bm_p;
  logic [DW-1:0][NSTD-1:0] bs_p;
  logic [DW-1:0][NFP:0]    bf_p;
  logic [DW-1:0][NVX-1:0]  bv_p;
  logic [7:0]       iqs_room, iqf_room, iqv_room;
  logic [NI-1:0]    is_v;  uop_t [NI-1:0]   is_u;
  logic [NLD:0]     ms_v;  uop_t [NLD:0]    ms_u;
  logic [NSTD-1:0]  ss_v;  uop_t [NSTD-1:0] ss_u;
  logic [NLD:0]     ld_block;
  logic             div_ok;
  dispatch_buf #(.N(DBI), .NP(NI), .NW(NWS)) dbi(.clk, .rst, .flush_all(cf), .kill, .in_v(ev_i), .in(ru), .in_r(er), .in_ports(ep_i), .need(need.in), .ready(iqi_rdy), .prdy,
    .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .out_v(bi_v), .out(bi_u), .out_r(bi_r), .out_ports(bi_p), .take(bi_t));
  iq_split #(.N(2*QINT), .NL(QMUL), .PQ(2), .NQ(NALU/2), .NP(NI), .NW(NWS)) iqi(.clk, .rst, .want(bi_v), .take(bi_t), .flush_all(cf), .kill, .enq(bi_u), .enq_r(bi_r),
    .enq_ports(bi_p), .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1), .hold(!div_ok), .iss_v(is_v), .iss(is_u));
  dispatch_buf #(.N(DBM), .NP(NLD+1), .NW(NW), .NS(5)) dbm(.clk, .rst, .flush_all(cf), .kill, .in_v(ev_m), .in(um), .in_r(em), .in_ports(ep_m), .need(need.me), .ready(iqm_rdy), .prdy,
    .wk_v, .wk_p, .out_v(bm_v), .out(bm_u), .out_r(bm_r), .out_ports(bm_p), .take(bm_t));
  // A vector load that keeps bytes of its old destination can follow the load that writes it two cycles later, not four: it is
  // woken for that register alone when the other load reads its registers.  If that load then misses, the load queue holds this one.
  logic [DW-1:0][4:0] bm_l;
  logic [NLD-1:0]     me_v;  preg_t [NLD-1:0] me_p;
  always_comb for (int e = 0; e < DW; e++) bm_l[e] = bm_u[e].fu == FU_LD && bm_u[e].isv ? 5'b00100 : 5'b0;
  iq_split #(.NL(QMEM), .NQ(0), .NP(NLD+1), .NW(NW), .NS(5), .NE(NLD)) iqm(.clk, .rst, .want(bm_v), .take(bm_t), .flush_all(cf), .kill, .enq(bm_u), .enq_r(bm_r), .ew_v(me_v), .ew_p(me_p), .enq_l(bm_l),
    .enq_ports(bm_p), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(~ld_block), .iss_v(ms_v), .iss(ms_u));
  dispatch_buf #(.N(DBS), .NP(NSTD), .NW(NW), .NS(1)) dbs(.clk, .rst, .flush_all(cf), .kill, .in_v(ev_s), .in(us), .in_r(es), .in_ports(ep_s), .need(need.st), .ready(iqs_rdy), .prdy,
    .wk_v, .wk_p, .out_v(bs_v), .out(bs_u), .out_r(bs_r), .out_ports(bs_p), .take(bs_t));
  assign bs_t = fit(bs_v, iqs_room);
  iq #(.N(QSTD), .NP(NSTD), .NW(NW), .NS(1)) iqs(.clk, .rst, .flush_all(cf), .kill, .enq_v(bs_t), .enq(bs_u), .enq_r(bs_r),
    .enq_ports(bs_p), .ready(), .room(iqs_room), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1), .iss_v(ss_v), .iss(ss_u));

  logic [NFP:0]     fs_v;  uop_t [NFP:0]    fs_u;
  logic             fdiv_ok;
  dispatch_buf #(.N(DBF), .NP(NFP+1), .NW(NWS)) dbf(.clk, .rst, .flush_all(cf), .kill, .in_v(ev_f), .in(ru), .in_r(er), .in_ports(ep_f), .need(need.fp), .ready(iqf_rdy), .prdy,
    .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .out_v(bf_v), .out(bf_u), .out_r(bf_r), .out_ports(bf_p), .take(bf_t));
  assign bf_t = fit(bf_v, iqf_room);
  // The same for scalar sums: the source that is added (flate) is woken for when the operation that writes it reads its operands
  logic [NFP-1:0]     fe_v;  preg_t [NFP-1:0] fe_p;
  logic [DW-1:0][2:0] bf_l;
  always_comb for (int e = 0; e < DW; e++) bf_l[e] = flate(bf_u[e]) == 2'd3 ? 3'b100 : flate(bf_u[e]) == 2'd2 ? 3'b010 : 3'b0;
  iq #(.N(QFP), .NP(NFP+1), .NW(NWS), .NE(NFP)) iqf(.clk, .rst, .flush_all(cf), .kill, .enq_v(bf_t), .enq(bf_u), .enq_r(bf_r),
    .enq_ports(bf_p), .ready(), .room(iqf_room), .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .ew_v(fe_v), .ew_p(fe_p), .enq_l(bf_l), .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok({fdiv_ok, 2'b11}), .iss_v(fs_v), .iss(fs_u));

  logic [NVX-1:0]   gs_v;  uop_t [NVX-1:0]  gs_u;
  logic             isfr;                    // pipe 0 reads the operands of a floating-point reduction
  logic [2:0]       fr_n;
  dispatch_buf #(.N(DBV), .NP(NVX), .NW(NW), .NS(5)) dbv(.clk, .rst, .flush_all(cf), .kill, .in_v(ev_v), .in(ru), .in_r(er), .in_ports(ep_v), .need(need.ve), .ready(iqv_rdy), .prdy,
    .wk_v, .wk_p, .out_v(bv_v), .out(bv_u), .out_r(bv_r), .out_ports(bv_p), .take(bv_t));
  assign bv_t = fit(bv_v, iqv_room);
  // A multiply-add that adds to its old destination needs that only in V2 (vlate).  The scheduler wakes it for that operand two
  // cycles early, when the operation that writes it reads its own operands.  If it is then two cycles behind that operation, its V2
  // takes the value straight from the other's V4; if three, its V1 does; later than that it has read the value like any other.
  logic [NVX-1:0]     ew_v, lo_v, ld_v;  preg_t [NVX-1:0] ew_p;  vreg_t [NVX-1:0] lo, ld;
  logic [DW-1:0][4:0] bv_l;
  always_comb for (int e = 0; e < DW; e++) bv_l[e] = vlate(bv_u[e]) ? 5'b00100 : 5'b0;          // the old destination is the third source
  iq #(.N(QV), .NP(NVX), .NW(NW), .NS(5), .NE(NVX)) iqv(.clk, .rst, .flush_all(cf), .kill, .enq_v(bv_t), .enq(bv_u), .enq_r(bv_r),
    .enq_ports(bv_p), .ready(), .room(iqv_room), .wk_v, .wk_p, .ew_v, .ew_p, .enq_l(bv_l), .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1),
    .hold(3'(isfr) + fr_n >= 3'd4), .iss_v(gs_v), .iss(gs_u));

  function automatic logic dead(input robid_t r); return cf || (kill.valid && younger(r, kill.rob)); endfunction

  // ------------------------------------------------------------------ operand read
  logic [NI-1:0]    rr_v;  uop_t [NI-1:0]   rr;
  logic [NLD:0]     rm_v;  uop_t [NLD:0]    rm;
  logic [NSTD-1:0]  rs_v;  uop_t [NSTD-1:0] rs;
  logic [NI-1:0]    ex_v;  uop_t [NI-1:0]   ex;
  xlen_t [NI-1:0]   ex_a, ex_b;
  xlen_t [NALU-1:0] ex_y;
  logic             m2_v, m3_v; uop_t m2, m3; xlen_t m3_y;
  logic [NFP:0]     rf_v, fx_v;  uop_t [NFP:0] rf, fx;               // the last one is the divider
  xlen_t [NFP:0]    fx_a, fx_b, fx_c;
  logic [NFP-1:0]   f2_v, f3_v, f4_v;  uop_t [NFP-1:0] f2, f3, f4;  xlen_t [NFP-1:0] f4_y;  logic [NFP-1:0][4:0] f4_fl;
  always_ff @(posedge clk) begin
    for (int p = 0; p < NI; p++) begin rr_v[p] <= is_v[p] && !dead(is_u[p].rob) && !rst; rr[p] <= is_u[p]; end
    for (int p = 0; p <= NLD; p++) begin rm_v[p] <= ms_v[p] && !dead(ms_u[p].rob) && !rst; rm[p] <= ms_u[p]; end
    for (int p = 0; p < NSTD; p++) begin rs_v[p] <= ss_v[p] && !dead(ss_u[p].rob) && !rst; rs[p] <= ss_u[p]; end
    for (int p = 0; p <= NFP; p++) begin rf_v[p] <= fs_v[p] && !dead(fs_u[p].rob) && !rst; rf[p] <= fs_u[p]; end
  end
  // vector pipes: g0 operand read, then V1 to V4
  logic [NVX-1:0][4:0] g_v;  uop_t [NVX-1:0][4:0] g;
  vreg_t [NVX-1:0]  vy2, vy4;  xlen_t [NVX-1:0] vxo;  logic [NVX-1:0][4:0] vfl4;  logic [NVX-1:0] vbnc;
  always_ff @(posedge clk)
    for (int p = 0; p < NVX; p++) begin
      g_v[p][0] <= gs_v[p] && !dead(gs_u[p].rob) && !rst; g[p][0] <= gs_u[p];
      // a reduction leaves the pipe after reading its operands
      for (int k = 1; k < 5; k++) begin g_v[p][k] <= g_v[p][k-1] && !(k == 1 && p == 0 && isfr) && !dead(g[p][k-1].rob) && !rst; g[p][k] <= g[p][k-1]; end
    end
  assign isfr = g_v[0][0] && g[0][0].op == 6'(VO_FRED);
  logic [NALU-1:0] ex_alu;                 // ALU or branch result this cycle
  assign ex_alu = ex_v[NALU-1:0];

  localparam int FRP = 2*NI + (NLD+1) + NSTD;         // first floating-point read port
  localparam int VRP = FRP + 3*(NFP+1);               // vector pipes: scalar operand and vl; memory operations: vl
  localparam int NRP = VRP + 2*NVX + NLD + 1;
  preg_t [NRP-1:0] rp;
  xlen_t [NRP-1:0] rv;
  localparam int NBY = NALU + 1 + NFP + NVX;          // results that go straight to a reader; also the first write ports
  localparam int NWP = NBY + 2 + (NLD+1) + NKC + 2;   // then dividers, loads, constants from rename, vl and the serial unit
  logic  [NBY-1:0] by_v;
  logic  [NWP-1:0] wp_v;  preg_t [NWP-1:0] wp_p;  xlen_t [NWP-1:0] wp_d;
  preg_t [CW+2:0]  ap;  xlen_t [CW+2:0] av;           // reads at the head: commit trace, operands of the serial unit, vl
  int_regfile #(.NR(NRP), .NB(NBY), .NW(NWP), .NA(CW+3)) rf_int(.clk, .rst, .rp, .rv, .by_v, .wp_v, .wp_p, .wp_d, .ap, .av);
  always_comb begin
    for (int i = 0; i < CW; i++) ap[i] = preg_t'(cw[i].pd[PRL-1:0]);
    ap[CW] = preg_t'(hu.ps1[PRL-1:0]); ap[CW+1] = preg_t'(hu.ps2[PRL-1:0]); ap[CW+2] = preg_t'(amt[AVL][PRL-1:0]);
    for (int p = 0; p < NALU; p++) begin by_v[p] = ex_alu[p] && ex[p].rdv; wp_v[p] = by_v[p] && !dead(ex[p].rob); wp_p[p] = ex[p].pd; wp_d[p] = ex_y[p]; end
    by_v[NALU] = m3_v && m3.rdv; wp_v[NALU] = by_v[NALU] && !dead(m3.rob); wp_p[NALU] = m3.pd; wp_d[NALU] = m3_y;
    for (int p = 0; p < NFP; p++) begin
      by_v[NALU+1+p] = f4_v[p] && f4[p].rdv; wp_v[NALU+1+p] = by_v[NALU+1+p] && !dead(f4[p].rob); wp_p[NALU+1+p] = f4[p].pd; wp_d[NALU+1+p] = f4_y[p];
    end
    for (int p = 0; p < NVX; p++) begin
      by_v[NALU+1+NFP+p] = g_v[p][2] && g[p][2].rdv && !vlong(g[p][2]) && !g[p][2].pd[PRL];
      wp_v[NALU+1+NFP+p] = by_v[NALU+1+NFP+p] && !dead(g[p][2].rob); wp_p[NALU+1+NFP+p] = g[p][2].pd; wp_d[NALU+1+NFP+p] = vxo[p];
    end
    wp_v[NBY] = div_done && !div_kill && divu.rdv;      wp_p[NBY] = divu.pd;    wp_d[NBY] = div_y;
    wp_v[NBY+1] = fdiv_done && !fdiv_kill && fdivu.rdv; wp_p[NBY+1] = fdivu.pd; wp_d[NBY+1] = fdiv_y;
    for (int p = 0; p <= NLD; p++) begin wp_v[NBY+2+p] = wb_v[p] && wb_rdv[p]; wp_p[NBY+2+p] = wb_p[p]; wp_d[NBY+2+p] = wb_d[p]; end
    for (int k = 0; k < NKC; k++) begin wp_v[NBY+3+NLD+k] = ren_go && kc_v[k]; wp_p[NBY+3+NLD+k] = kc_p[k]; wp_d[NBY+3+NLD+k] = kc_d[k]; end
    wp_v[NWP-2] = v_vlw; wp_p[NWP-2] = preg_t'(amt[AVL][PRL-1:0]); wp_d[NWP-2] = v_vld;
    wp_v[NWP-1] = y_wr;  wp_p[NWP-1] = hu.pd;                      wp_d[NWP-1] = y_d;
  end
  always_comb begin
    for (int p = 0; p < NI; p++) begin rp[2*p] = rr[p].ps1; rp[2*p+1] = rr[p].ps2; end
    for (int p = 0; p <= NLD; p++) rp[2*NI+p] = rm[p].ps1;
    for (int p = 0; p < NSTD; p++) rp[2*NI+NLD+1+p] = rs[p].ps1;
    for (int p = 0; p <= NFP; p++) begin rp[FRP+3*p] = rf[p].ps1; rp[FRP+3*p+1] = rf[p].ps2; rp[FRP+3*p+2] = rf[p].ps3; end
    for (int p = 0; p < NVX; p++) begin rp[VRP+2*p] = g[p][0].ps1; rp[VRP+2*p+1] = g[p][0].ps5; end
    for (int p = 0; p <= NLD; p++) rp[VRP+2*NVX+p] = rm[p].ps5;
  end

  // vector registers: pipes read vs1 vs2 vd v0; memory operations v0, then the old destination; stores their data
  localparam int NVR = 4*NVX + 2*(NLD+1) + NSTD, NVW = 2*NVX + NLD + 1 + 1;
  preg_t [NVR-1:0] vrp;  vreg_t [NVR-1:0] vrd, vrv;
  logic  [NVW-1:0] vwv;  preg_t [NVW-1:0] vwp;  vreg_t [NVW-1:0] vwd;
  logic  [NLD:0]   vl_v; preg_t [NLD:0] vl_p, vl_o; vreg_t [NLD:0] vl_d; logic [NLD:0][15:0] vl_bm, vl_fm;   // vector load data
  always_comb begin
    for (int p = 0; p < NVX; p++) begin vrp[4*p] = g[p][0].ps1; vrp[4*p+1] = g[p][0].ps2; vrp[4*p+2] = g[p][0].ps3; vrp[4*p+3] = g[p][0].ps4; end
    for (int p = 0; p <= NLD; p++) begin vrp[4*NVX+p] = rm[p].ps4; vrp[4*NVX+NLD+1+p] = vl_o[p]; end
    for (int p = 0; p < NSTD; p++) vrp[4*NVX+2*(NLD+1)+p] = rs[p].ps1;
    for (int r = 0; r < NVR; r++) begin
      vrv[r] = vrd[r];
      for (int p = 0; p < NVX; p++) begin
        if (g_v[p][2] && g[p][2].rdv && !vlong(g[p][2]) && g[p][2].pd == vrp[r]) vrv[r] = vy2[p];
        if (g_v[p][4] && g[p][4].rdv && vlong(g[p][4]) && g[p][4].pd == vrp[r]) vrv[r] = vy4[p];
      end
    end
    for (int p = 0; p < NVX; p++) begin
      vwv[2*p] = g_v[p][2] && g[p][2].rdv && !vlong(g[p][2]) && g[p][2].pd[PRL] && !dead(g[p][2].rob); vwp[2*p] = g[p][2].pd; vwd[2*p] = vy2[p];
      vwv[2*p+1] = g_v[p][4] && g[p][4].rdv && vlong(g[p][4]) && !dead(g[p][4].rob); vwp[2*p+1] = g[p][4].pd; vwd[2*p+1] = vy4[p];
    end
    vwv[NVW-1] = fr_done; vwp[NVW-1] = fr_u.pd; vwd[NVW-1] = fr_y;
    for (int p = 0; p <= NLD; p++) begin
      vwv[2*NVX+p] = vl_v[p]; vwp[2*NVX+p] = vl_p[p];
      for (int b = 0; b < 16; b++) vwd[2*NVX+p][8*b +: 8] = vl_bm[p][b] ? vl_d[p][8*b +: 8] : vl_fm[p][b] ? 8'hff : vrd[4*NVX+NLD+1+p][8*b +: 8];
    end
  end
  always_comb
    for (int p = 0; p < NVX; p++) begin
      // not a reduction: it leaves pipe 0 here, and its result comes from elsewhere and later
      ew_v[p] = g_v[p][0] && g[p][0].rdv && vlong(g[p][0]) && !(p == 0 && isfr); ew_p[p] = g[p][0].pd;
      lo_v[p] = 0; lo[p] = '0; ld_v[p] = 0; ld[p] = '0;
      for (int q = 0; q < NVX; q++) if (g_v[q][4] && g[q][4].rdv && vlong(g[q][4])) begin
        if (g_v[p][1] && vlate(g[p][1]) && g[q][4].pd == g[p][1].ps3) begin lo_v[p] = 1; lo[p] = vy4[q]; end
        if (g_v[p][2] && vlate(g[p][2]) && g[q][4].pd == g[p][2].ps3) begin ld_v[p] = 1; ld[p] = vy4[q]; end
      end
    end
  for (genvar p = 0; p < NVX; p++) begin : vps
    vpipe #(.FP(p < NVFP), .MU(p >= NVX - NVMU), .MX(p == NVX-1)) vp(.clk, .rst, .frm, .v(g_v[p][0]), .u(g[p][0]), .s1(vrv[4*p]), .s2(vrv[4*p+1]), .od(vrv[4*p+2]), .v0(vrv[4*p+3]),
      .x(rv[VRP+2*p]), .vl(rv[VRP+2*p+1][7:0]), .lo_v(lo_v[p]), .lo(lo[p]), .ld_v(ld_v[p]), .ld(ld[p]), .bnc(vbnc[p]), .y2(vy2[p]), .xo(vxo[p]), .y4(vy4[p]), .fl4(vfl4[p]));
  end
  // floating-point reductions
  logic       fr_done;  uop_t fr_u;  vreg_t fr_y;  logic [4:0] fr_fl;
  vfred vfr(.clk, .rst, .frm, .flush_all(cf), .kill, .v(isfr && !dead(g[0][0].rob)), .u(g[0][0]), .s1(vrv[0]), .s2(vrv[1]), .od(vrv[2]), .v0(vrv[3]), .vl(rv[VRP+1][7:0]),
    .n(fr_n), .done(fr_done), .du(fr_u), .y(fr_y), .fl(fr_fl));
  // bytes of a vector memory operation, and the smallest access that holds them
  logic [NLD:0][15:0] mb, mf;  logic [NLD:0][2:0] mz;  logic [NLD:0] mbad;
  always_comb
    for (int p = 0; p <= NLD; p++) begin
      logic [7:0] e; logic whole; logic [1:0] w;
      w = rm[p].instr[13:12]; whole = rm[p].instr[24:20] == 5'd8;
      mb[p] = '0; mf[p] = '0; mz[p] = 0;
      for (int b = 0; b < 16; b++) begin
        e = (8'(rm[p].vk) << (3'd4 - 3'(w))) + (8'(b) >> w);
        mb[p][b] = whole || (e < rv[VRP+2*NVX+p][7:0] && (rm[p].instr[25] || vrv[4*NVX+p][e[6:0]]));
        // with vl = 0 nothing is written, the tail included
        mf[p][b] = rv[VRP+2*NVX+p][7:0] != 0 && (e >= rv[VRP+2*NVX+p][7:0] ? rm[p].vta : rm[p].vma);
        if (mb[p][b]) mz[p] = b > 7 ? 3'd4 : b > 3 ? 3'd3 : b > 1 ? 3'd2 : 3'(b);
      end
      mbad[p] = !whole && rm[p].vnold && rv[VRP+2*NVX+p][7:0] == 0;       // nothing may be written, and the old value was not kept
    end
  always_comb for (int p = 0; p < NLD; p++) begin me_v[p] = rm_v[p] && rm[p].isv; me_p[p] = rm[p].pd; end
  always_ff @(posedge clk)
    if (rst) vk_need <= '0;
    else for (int p = 0; p < NLD; p++) if (rm_v[p] && rm[p].isv) vk_need[vk_h(rm[p].pc)] <= (mb[p] | mf[p]) != 16'hffff;

  // ------------------------------------------------------------------ execute
  logic [NALU-1:0] ex_taken;
  xlen_t [NALU-1:0] ex_tgt;
  always_ff @(posedge clk)
    for (int p = 0; p < NI; p++) begin
      ex_v[p] <= rr_v[p] && !dead(rr[p].rob) && !rst; ex[p] <= rr[p]; ex_a[p] <= rv[2*p]; ex_b[p] <= rv[2*p+1];
    end
  for (genvar p = 0; p < NALU; p++) begin : alus
    alu a(.u(ex[p]), .a(ex_a[p]), .b(ex_b[p]), .y(ex_y[p]), .taken(ex_taken[p]), .tgt(ex_tgt[p]));
  end
  // Multiplier and divider share a port: the divider is seldom used, and works by itself once it has its operands.  On the port of an
  // ALU multiplies, which often wait for loads, filled its queue and drove the simple work to the other ALUs.
  mulpipe mul(.clk, .op(ex[NALU].op[4:0]), .w(ex[NALU].w), .a(ex_a[NALU]), .b(ex_b[NALU]), .y(m3_y));
  wire ex_mul = ex_v[NALU] && ex[NALU].fu == FU_MUL, ex_div = ex_v[NALU] && ex[NALU].fu == FU_DIV;
  always_ff @(posedge clk) begin
    m2_v <= ex_mul && !dead(ex[NALU].rob) && !rst; m2 <= ex[NALU];
    m3_v <= m2_v && !dead(m2.rob) && !rst;      m3 <= m2;
  end
  uop_t  divu; xlen_t div_y; logic div_busy, div_done, div_kill;
  assign div_kill = cf || (kill.valid && younger(divu.rob, kill.rob));
  assign div_ok = !div_busy && !(rr_v[NALU] && rr[NALU].fu == FU_DIV) && !ex_div;
  divider div(.clk, .rst, .start(ex_div && !dead(ex[NALU].rob)), .kill(div_kill && div_busy), .op(ex[NALU].op[4:0]), .w(ex[NALU].w),
              .a(ex_a[NALU]), .b(ex_b[NALU]), .busy(div_busy), .done(div_done), .ack(1'b1), .y(div_y));
  always_ff @(posedge clk) if (ex_div) divu <= ex[NALU];

  // floating point
  always_ff @(posedge clk) begin
    for (int p = 0; p <= NFP; p++) begin
      fx_v[p] <= rf_v[p] && !dead(rf[p].rob) && !rst; fx[p] <= rf[p];
      fx_a[p] <= rv[FRP+3*p]; fx_b[p] <= rv[FRP+3*p+1]; fx_c[p] <= rv[FRP+3*p+2];
    end
    for (int p = 0; p < NFP; p++) begin
      f2_v[p] <= fx_v[p] && !dead(fx[p].rob) && !rst; f2[p] <= fx[p];
      f3_v[p] <= f2_v[p] && !dead(f2[p].rob) && !rst; f3[p] <= f2[p];
      f4_v[p] <= f3_v[p] && !dead(f3[p].rob) && !rst; f4[p] <= f3[p];
    end
  end
  // A sum that adds to itself (flate).  In its first stage the operation looks for the one that writes its addend: in the last stage
  // of a pipe, the value is kept for the second stage (fl_d); a stage before that, the second stage takes it from that pipe's result
  // (fl_dir, fl_q).  Either way it has not read the value with its other operands.
  logic [NFP-1:0] fl_now, fl_nxt, fl_dir;  logic [NFP-1:0][$clog2(NFP)-1:0] fl_w, fl_q;  xlen_t [NFP-1:0] fl_x, fl_d;
  always_comb
    for (int p = 0; p < NFP; p++) begin
      preg_t t;
      t = flate(fx[p]) == 2'd3 ? fx[p].ps3 : fx[p].ps2;
      fl_now[p] = 0; fl_nxt[p] = 0; fl_w[p] = '0; fl_x[p] = '0; fe_v[p] = rf_v[p] && rf[p].rdv; fe_p[p] = rf[p].pd;
      if (fx_v[p] && flate(fx[p]) != 0) for (int q = 0; q < NFP; q++) begin
        if (f4_v[q] && f4[q].rdv && f4[q].pd == t) begin fl_now[p] = 1; fl_x[p] = f4_y[q]; end
        if (f3_v[q] && f3[q].rdv && f3[q].pd == t) begin fl_nxt[p] = 1; fl_w[p] = $clog2(NFP)'(q); end
      end
    end
  always_ff @(posedge clk) begin fl_dir <= fl_nxt; fl_q <= fl_w; fl_d <= fl_x; end
  for (genvar p = 0; p < NFP; p++) begin : fps
    logic yv;
    fp_arith_pipe fp(.clk, .rst, .v(rf_v[p]), .frm, .instr(rf[p].instr), .a(fx_a[p]), .b(fx_b[p]), .c(fx_c[p]), .lc(fl_now[p] || fl_nxt[p]),
      .cl(fl_dir[p] ? f4_y[fl_q[p]] : fl_d[p]), .y(f4_y[p]), .fl(f4_fl[p]), .yv);
    fp_result: assert property (@(posedge clk) disable iff (rst) f4_v[p] |-> yv);
  end
  uop_t  fdivu; xlen_t fdiv_y; logic [4:0] fdiv_fl; logic fdiv_busy, fdiv_done, fdiv_kill;
  assign fdiv_kill = cf || (kill.valid && younger(fdivu.rob, kill.rob));
  assign fdiv_ok = !fdiv_busy && !rf_v[NFP] && !fx_v[NFP];
  fp_divsqrt_pipe fdiv(.clk, .rst, .start(fx_v[NFP] && !dead(fx[NFP].rob)), .kill(fdiv_kill && fdiv_busy), .frm, .instr(fx[NFP].instr),
                .a(fx_a[NFP]), .b(fx_b[NFP]), .busy(fdiv_busy), .done(fdiv_done), .y(fdiv_y), .fl(fdiv_fl));
  always_ff @(posedge clk) if (fx_v[NFP]) fdivu <= fx[NFP];

  // branch resolution: the older of two mispredictions wins
  logic [1:0] bmis;
  always_comb
    for (int p = 0; p < 2; p++)
      bmis[p] = ex_v[p] && ex[p].fu == FU_BR && !dead(ex[p].rob)
                && (ex_taken[p] != ex[p].ptaken || (ex_taken[p] && ex_tgt[p] != ex[p].ptgt));
  wire bsel = bmis[1] && (!bmis[0] || younger(ex[0].rob, ex[1].rob));
  always_ff @(posedge clk) begin
    kill.valid <= |bmis && !rst; kill.rob <= ex[bsel].rob;
    brd.valid <= |bmis && !rst; brd.ftq <= ex[bsel].ftq; brd.istaken <= ex_taken[bsel]; brd.bt <= ex[bsel].bt;
    brd.pc  <= ex_taken[bsel] ? ex_tgt[bsel] : ex[bsel].pc + (ex[bsel].rvc ? 64'd2 : 64'd4);
    brd.epc <= ex[bsel].pc + (ex[bsel].rvc ? 64'd0 : 64'd2);
    brd_ck  <= ex[bsel].ck;
  end

  // ------------------------------------------------------------------ memory
  logic  [NLD:0] lw_v;                                  // vector load about to deliver its data
  logic  [NLD:0] wb_v, wb_rdv, lx_v, lx_pf;  preg_t [NLD:0] wb_p;  xlen_t [NLD:0] wb_d, lx_tval;  robid_t [NLD:0] wb_rob, lx_rob;
  logic  [1:0]   sta_v;  robid_t [1:0] sta_rob;           // stores whose address is known
  logic  [1:0]   viol_v; robid_t [1:0] viol_rob; logic [NLQ-1:0] lost_v; robid_t [NLQ-1:0] lost_rob;
  logic  [3:0]   cm_ld, cm_st;
  logic          ns_v, ns_done, ns_exc, sq_idle, io_busy;
  logic  [3:0]   ns_cause;
  xlen_t         sa, sb, ns_rd;
  logic  [7:0]   svl;                                   // vl for the instruction at the head
  logic  [NLD:0] mbn_v;  robid_t [NLD:0] mbn_rob;       // vector memory operations that need the serial unit
  logic  [CW-1:0][SQL-1:0] cs_i;
  uop_t          hu;                                    // instruction at the head
  wire sysop_t   hop = sysop_t'(hu.op[4:0]);
  logic          vm_v, vm_we, vm_chk;  logic [1:0] vm_size;  xlen_t vm_a, vm_wd;     // vector element access
  sqid_t [NSTD-1:0] sd_sq, si_sq;  vreg_t [NSTD-1:0] sd_d;  logic [NSTD-1:0] sd_v;
  always_comb for (int p = 0; p < NSTD; p++) si_sq[p] = ss_u[p].sq;
  logic [DW-1:0] al_v;
  always_comb begin
    for (int p = 0; p < NSTD; p++) begin sd_v[p] = rs_v[p] && !dead(rs[p].rob); sd_sq[p] = rs[p].sq; sd_d[p] = rs[p].ps1[PRL] ? vrv[4*NVX+2*(NLD+1)+p] : 128'(rv[2*NI+NLD+1+p]); end
    al_v = dqv;
  end
  preg_t [NLD-1:0] ao_p;  logic [NLD-1:0] ao_r;  preg_t ow_p;  logic ow_r;
  // ready for a cycle already: the value is in the register file by the time the load merges it, two cycles on
  always_comb begin for (int p = 0; p < NLD; p++) ao_r[p] = prdy[ao_p[p]]; ow_r = prdy[ow_p]; end
  lsu lsu(.clk, .rst, .nopf, .cf, .irq_take, .kill, .rob_head, .al_go(ren_go), .al_v, .al(ru), .lw_v, .sq_tail, .ao_p, .ao_r, .ow_p, .ow_r,
    .rl_v(rm_v[NLD-1:0]), .rl(rm[NLD-1:0]), .rl_a(rv[2*NI +: NLD]), .rl_x(rv[VRP+2*NVX +: NLD]), .rs_v(rm_v[NLD]), .rs(rm[NLD]), .rs_a(rv[2*NI+NLD]),
    .rl_bm(mb), .rl_fm(mf), .rl_sz(mz), .rl_bad(mbad), .vl_v, .vl_p, .vl_o, .vl_d, .vl_bm, .vl_fm, .mbn_v, .mbn_rob,
    .cs_i, .cs_a(tr_vsl), .cs_l(tr_vsp), .cs_d(tr_vsq), .cs_m(tr_vsm),
    .sd_v, .sd_sq, .sd_d, .si_v(ss_v), .si_sq, .ld_block, .wb_v, .wb_rdv, .wb_p, .wb_d, .sp_v, .sp_p, .sp_bad, .sp_bp, .wb_rob, .sta_v, .sta_rob, .lx_v, .lx_rob, .lx_tval, .lx_pf, .ctx(dctx), .pmpcfg, .pmpaddr, .tlb_flush,
    .tlb_fill(dw_fill), .wks_v(dw_busy), .wks_ns(dw_bns), .wks_vpn(dw_vpn), .walk_id(dw_id), .tlb_e, .walk_v(dw_v), .walk_va(dw_va), .walk_ns(dw_ns), .ns_ctx, .ns_hv(y_hv), .ns_hx(y_hx), .ns_mis(hl_mis), .pw_v, .pw_we, .pw_pa, .pw_wd, .pw_ack, .pw_d, .ns_cbo(hu.instr[22:20]), .l2_fl(d_fl), .l2_inv(d_inv), .l2_fdone(d_fdone),
    .viol_v, .viol_rob, .lost_v, .lost_rob, .cm_ld, .cm_st, .lq_head, .sq_head, .sq_cp, .ns_v, .ns_op(hop == S_VEC ? (vm_we ? S_VST : S_VLD) : hop == S_HLV ? S_VLD : hop == S_HSV ? S_VST : hop), .ns_chk(hop == S_VEC ? vm_chk : hl_chk), .ns_f5(hop == S_VEC || y_hv ? 5'b11111 : hu.instr[31:27]),
    .ns_size(hop == S_VEC ? vm_size : hl_mis ? 2'd0 : hu.msize), .ns_addr(ns_a), .ns_wd(hop == S_VEC ? vm_wd : y_hv ? sb >> {hl_k, 3'b0} : sb), .ns_done, .ns_exc, .ns_cause, .ns_rd, .sq_idle, .io_busy,
    .io_v, .io_we, .io_addr, .io_wd, .io_size, .io_ack, .io_rd, .l2_v(d_v), .l2_we(d_we), .l2_line(d_line), .l2_wd(d_wd),
    .l2_id(d_id), .l2_rdy(d_rdy), .l2_m(d_m), .l2_sp(d_sp), .l2_wk(d_wk), .hartid, .mw, .lr_v(dr_v), .lr(dr), .lr_rdy(dr_rdy), .ev_dmiss(ev[2]), .ev_pf(ev[3]), .ev_fwd(ev[4]),
    .vs_v(tr_vst), .vs_a(tr_vsa), .vs_d(tr_vsd), .vs_s(tr_vss));

  // ------------------------------------------------------------------ system operations, run at the head
  typedef enum logic [1:0] {Y_IDLE, Y_EX, Y_DONE} yst_t;
  yst_t        yst;
  logic        y_fin, y_exc, y_wr;
  logic [4:0]  y_cause;
  xlen_t       y_d;
  logic        csr_ill, mret_ill, sret_ill, wfi_ill, sfence_ill, irq, trap, trap_int, irq_take;
  logic [3:0]  irq_cause;
  xlen_t       csr_rd, trap_vec, ret_pc;
  wire         y_csr = hop inside {S_CSRRW, S_CSRRS, S_CSRRC};
  logic        cbi_ill, cbc_ill, cbz_ill;
  wire         cbo_ill = hop == S_CBO && (hu.instr[22:20] == 0 ? cbi_ill : hu.instr[22] ? cbz_ill : cbc_ill);
  logic        csr_vir, sret_vir, wfi_vir, sfence_vir, sinval_vir, cbi_vir, cbc_vir, cbz_vir, sinval_ill, hfence_ill, gfence_ill, hlv_ill;
  wire         cbo_vir = hu.instr[22:20] == 0 ? cbi_vir : hu.instr[22] ? cbz_vir : cbc_vir;
  function automatic logic [4:0] icause(input logic v); return v ? 5'd22 : 5'd2; endfunction      // virtual or illegal instruction
  // Hypervisor loads and stores use the port at the head, in the guest's context.  A misaligned one goes byte by byte; a store
  // checks every byte first.
  wire         y_hv = isys(hu) && hop inside {S_HLV, S_HSV};
  wire         y_hx = y_hv && hop == S_HLV && hu.instr[21];
  logic [2:0]  hl_k;
  logic        hl_ckd, hl_gap;               // all bytes checked; between two requests
  xlen_t       hl_d;
  wire         hl_mis = y_hv && (sa[2:0] & 3'((4'd1 << hu.msize) - 4'd1)) != 0;
  wire         hl_chk = hl_mis && hop == S_HSV && !hl_ckd;
  wire         hl_end = !hl_mis || hl_k == 3'((4'd1 << hu.msize) - 4'd1);
  xlen_t       hl_r;                          // the loaded value, whole or gathered so far
  assign hl_r = hl_mis ? hl_d | (64'(ns_rd[7:0]) << {hl_k, 3'b0}) : ns_rd;
  function automatic xlen_t hlext(input xlen_t d, input logic [1:0] sz, input logic u);
    case (sz)
      2'd0: return {{56{d[7] & ~u}}, d[7:0]};
      2'd1: return {{48{d[15] & ~u}}, d[15:0]};
      2'd2: return {{32{d[31] & ~u}}, d[31:0]};
      default: return d;
    endcase
  endfunction
  always_ff @(posedge clk)
    if (rst || yst != Y_EX) begin hl_k <= 0; hl_ckd <= 0; hl_gap <= 0; hl_d <= 0; end
    else begin
      hl_gap <= y_hv && ns_done;
      if (y_hv && ns_done) begin hl_k <= hl_end ? 3'd0 : hl_k + 1; hl_d <= hl_r; if (hl_end) hl_ckd <= 1; end
    end
  vctx_t       ns_ctx;
  assign ns_ctx = y_hv ? hctx : dctx;
  vctx_t       pmctx;                         // hlvx reads as a fetch does: no pointer masking
  xlen_t       ns_a;
  always_comb begin pmctx = ns_ctx; if (y_hx) pmctx.pmm = 0; end
  assign ns_a = pm(hop == S_VEC ? vm_a : y_hv ? sa + 64'(hl_k) : sa, pmctx);
  wire         y_mem = hop inside {S_LR, S_SC, S_AMO, S_CBO} && !cbo_ill;
  wire         y_wen = hop == S_CSRRW || hu.instr[19:15] != 0;
  // earlier stores may hold page-table entries, so satp waits for them
  wire         y_csrgo = !(hu.instr[31:20] inside {12'h180, 12'h280, 12'h680}) || sq_idle;
  // entries are tagged with the address space, so changing satp invalidates nothing unless the mode changes
  always_comb begin
    tlb_flush = '0;
    if (satp_mch) tlb_flush.v = 1;
    else if (rw_v && rw_done && rw_ok) tlb_flush = '{1'b1, 1'b1, cr[0].tval[58:12], 1'b0, 16'b0};      // what the TLBs hold is out of date
    else if (yst == Y_EX && hop == S_SFENCE && y_fin && !y_exc && hu.instr[31:25] != 7'h0c)
      tlb_flush = '{1'b1, hu.instr[19:15] != 0, sa[58:12], hu.instr[24:20] != 0, sb[15:0]};
    // entries are found by guest virtual address, so a fence on guest physical ones clears everything
    else if (yst == Y_EX && hop == S_HFENCE && y_fin && !y_exc) tlb_flush = hu.instr[30] ? '{1'b1, 1'b0, 47'b0, 1'b0, 16'b0}
                                                                            : '{1'b1, hu.instr[19:15] != 0, sa[58:12], hu.instr[24:20] != 0, sb[15:0]};
  end
  wire         head_v = rob_head != rob_tail;
  assign hu = cw[0];
  assign ns_v = yst == Y_EX && (y_mem || vm_v || (y_hv && !hlv_ill && !hl_gap));
  logic        v_fin, v_exc, v_mexc, v_dirty, vcw, vxsat;
  logic [3:0]  v_cause;
  logic [4:0]  v_ffl;
  logic [1:0]  vxrm;
  xlen_t       v_rd, v_tval, vcd, vtype, v_vld;
  logic        v_vlw, vtw, cvdirty;
  logic [7:0]  vtd;
  logic [31:0][VPL-1:0] vmp;
  always_comb for (int r = 0; r < 32; r++) vmp[r] = amt[64+r][VPL-1:0];
  vec #(.NVR(NVR), .NVW(NVW)) vec(.clk, .rst, .go(yst == Y_EX && hop == S_VEC), .i(hu.instr), .x1(sa), .x2(sb), .von(vs != 0), .fon(fs != 0), .don(dot_en), .frm, .ffl(v_ffl), .fin(v_fin), .exc(v_exc), .memexc(v_mexc),
    .cause(v_cause), .rd(v_rd), .tval(v_tval), .dirty(v_dirty), .cw(vcw), .ca(hu.instr[31:20]), .cd(vcd), .vl(svl), .vlw(v_vlw), .vld(v_vld), .vtype_r(vtype), .vt(avt[7:0]), .vill(avt[8]), .vtw, .vtd,
    .mp(vmp), .fr_p(vrp), .fr_d(vrd), .fw_v(vwv), .fw_p(vwp), .fw_d(vwd), .vstart, .vxrm,
    .vxsat, .m_v(vm_v), .m_we(vm_we), .m_chk(vm_chk), .m_size(vm_size), .m_a(vm_a), .m_wd(vm_wd), .m_done(ns_done), .m_exc(ns_exc), .m_cause(ns_cause), .m_rd(ns_rd), .cp_v, .cp_r, .cp_d);
  always_comb begin
    y_fin = 0; y_exc = 0; y_cause = 5'd2; y_d = csr_rd;
    if (yst == Y_EX) case (hop)
      S_CSRRW, S_CSRRS, S_CSRRC: begin y_fin = y_csrgo; y_exc = csr_ill; y_cause = icause(csr_vir); end
      S_MRET:   begin y_fin = 1; y_exc = mret_ill; end
      S_SRET:   begin y_fin = 1; y_exc = sret_ill; y_cause = icause(sret_vir); end
      S_WFI:    begin y_fin = 1; y_exc = wfi_ill; y_cause = icause(wfi_vir); end
      S_SFENCE: begin y_fin = sq_idle; y_exc = hu.instr[31:25] == 7'h0c ? sinval_ill : sfence_ill; y_cause = icause(hu.instr[31:25] == 7'h0c ? sinval_vir : sfence_vir); end
      S_HFENCE: begin y_fin = sq_idle; y_exc = hu.instr[30] ? gfence_ill : hfence_ill; y_cause = icause(virt); end
      S_HLV, S_HSV: begin y_fin = hlv_ill || (ns_done && (ns_exc || (hl_end && !hl_chk))); y_exc = hlv_ill || ns_exc; y_cause = hlv_ill ? icause(virt) : 5'(ns_cause);
                          y_d = hlext(hl_r, hu.msize, hu.instr[20]); end
      S_FENCE:  y_fin = sq_idle;
      S_FENCEI: y_fin = sq_idle;                            // fetches find newer data in any data cache through L2
      S_VEC:    begin y_fin = v_fin; y_exc = v_exc; y_cause = 5'(v_cause); y_d = v_rd; end
      S_CBO:    begin y_fin = cbo_ill || ns_done; y_exc = cbo_ill || ns_exc; y_cause = cbo_ill ? icause(cbo_vir) : 5'(ns_cause); end
      default:  begin y_fin = ns_done; y_exc = ns_exc; y_cause = 5'(ns_cause); y_d = ns_rd; end
    endcase
    y_wr = y_fin && !y_exc && hu.rdv;
  end
  xlen_t yret;
  always_ff @(posedge clk) begin
    ic_inval <= yst == Y_EX && hop == S_FENCEI && sq_idle && !rst;
    if (rst || cf) yst <= Y_IDLE;
    else case (yst)
      Y_IDLE: if (head_v && hu.fu == FU_SYS && !cr[0].done_a && !irq_take && !trap) begin
                yst <= Y_EX; sa <= hu.ps1 == 0 ? '0 : av[CW]; sb <= hu.ps2 == 0 ? '0 : av[CW+1]; svl <= av[CW+2][7:0];
              end
      Y_EX:   if (y_fin) begin yst <= Y_DONE; yret <= ret_pc; end
      default: yst <= Y_IDLE;
    endcase
  end
  logic [3:0] cinstr;
  // what the performance counters can count, in the order of their selectors (0x101 up)
  logic [NHEV-1:0][3:0] hev;
  logic [4:0] fp_fl;
  logic       fp_dirty;
  csr csr(.clk, .rst, .hartid, .dot_en, .acc(yst == Y_EX && y_csr && y_csrgo), .addr(hu.instr[31:20]), .op(hop == S_CSRRW ? 2'd0 : hop == S_CSRRS ? 2'd1 : 2'd2),
    .wen(y_wen), .wdata(hu.instr[14] ? 64'(hu.instr[19:15]) : sa), .rdata(csr_rd), .illegal(csr_ill), .virtual_(csr_vir),
    .trap, .trap_int, .trap_cause(trap_int ? 5'(irq_cause) : cr[0].cause), .trap_pc(hu.pc), .trap_val(trap_int ? '0 : cr[0].tval), .trap_vec,
    .trap_val2(gpf ? fgpa >> 2 : '0), .trap_inst(gpf && fimp != 0 ? (fimp == 2'd1 ? 64'h3000 : 64'h3020) : '0), .trap_gva(!trap_int && fgva),
    .mret(yst == Y_EX && hop == S_MRET && !mret_ill), .sret(yst == Y_EX && hop == S_SRET && !sret_ill), .ret_pc,
    .mret_ill, .sret_ill, .wfi_ill, .sfence_ill, .cbi_ill, .cbc_ill, .cbz_ill, .sinval_ill, .hfence_ill, .gfence_ill, .hlv_ill,
    .sret_vir, .wfi_vir, .sfence_vir, .sinval_vir, .cbi_vir, .cbc_vir, .cbz_vir, .hctx, .vsatp, .hgatp, .virt, .hev, .ninstr(cinstr), .fp_fl, .fp_dirty, .fs, .frm, .vs, .v_dirty(v_dirty || cvdirty), .vcw, .vcd, .vl(64'(svl)), .vtype, .vstart, .vxrm, .vxsat, .ictx, .dctx, .satp, .pmpcfg, .pmpaddr, .satp_wr, .satp_mch, .prv, .mtip, .msip, .meip, .seip, .mtime, .irq, .irq_cause);

  // ------------------------------------------------------------------ commit
  // An interrupt is taken in front of the oldest instruction, done or not: in a smooth loop all of them are done by the time they are the
  // oldest.  But a system instruction has had its effect here, and so has a load from a device.  While one waits, instructions commit one
  // by one, so that it is not always a load that is looked at
  wire            hfx = cr[0].done_a && (hu.fu inside {FU_SYS, FU_LD} || cr[0].exc);
  assign irq_take = irq && head_v && hu.first && !cf && !hfx && yst == Y_IDLE && !io_busy && !io_v;
  logic [3:0]     ncl;
  // fences, instruction and data cache misses, branch recoveries, ordering replays, branches, loads, stores, instruction and data TLB fills
  assign hev = {4'(dw_fill), 4'(iw_fill), cm_st, cm_ld, nbr, 4'(ev[6]), 4'(ev[5]), 4'(ev[2]), 4'(ev[0]), 4'(yst == Y_EX && hop == S_FENCE && y_fin)};
  logic           cflush, pfreal;                 // the fault at the head has been confirmed
  always_ff @(posedge clk) if (rst || trap || cf) pfreal <= 0; else if (rw_v && rw_done && !rw_ok) pfreal <= 1;
  // about the fault at the head: guest page fault; its address is a guest virtual one
  wire            gpf  = cr[0].cause inside {5'd20, 5'd21, 5'd23};
  wire            fgva = cr[0].cause inside {5'd0, 5'd1, 5'd3, 5'd12, 5'd20} ? virt
                         : cr[0].cause inside {5'd4, 5'd5, 5'd6, 5'd7, 5'd13, 5'd15, 5'd21, 5'd23} && (y_hv || dctx.v);
  assign rw_ctx = cr[0].cause == 5'd12 ? ictx : ns_ctx;
  always_ff @(posedge clk) if (rw_v && rw_done) begin fgpa <= rw_gpa; fimp <= rw_imp; end
  assign rw_acc = y_hx ? 2'd3 : cr[0].cause == 5'd12 ? 2'd2 : cr[0].cause == 5'd13 || (isys(hu) && hop == S_CBO && !hu.instr[22]) ? 2'd0 : 2'd1;
  xlen_t          cflush_pc;
  always_comb begin
    logic stop; logic [2:0] ncf;
    cv = '0; nc = 0; cm_ld = 0; cm_st = 0; nbr = 0; ncf = 0; trap = 0; trap_int = 0; cflush = 0; rw_v = 0; cflush_pc = '0; train = '0;
    stop = cf; fp_fl = '0; fp_dirty = 0; ncl = 0; td_el = 0; td_c = 0; vtw = 0; vtd = '0; cvdirty = 0; tr_vs = '0; cs_i = '0;
    tr_v = '0; tr_rdv = '0; tr_pc = '0; tr_wd = '0; tr_instr = '0; tr_rd = '0; tr_sync = '0;
    if (irq_take) begin trap = 1; trap_int = 1; cflush = 1; cflush_pc = trap_vec; stop = 1; end
    for (int i = 0; i < CW; i++) begin
      uop_t c;
      c = cw[i];
      if (irq && i != 0) stop = 1;
      // instructions past a branch that is being recovered this cycle are on the wrong path
      if (!stop && cwv[i] && cr[i].done_a && cr[i].done_b && !(kill.valid && younger(c.rob, kill.rob))) begin
        if (cr[i].exc) begin
          stop = 1;
          if (i == 0) begin
            // a page fault is confirmed by a walk made after older stores have reached the cache: one of them may just have
            // made the page valid
            if (cr[i].cause inside {5'd12, 5'd13, 5'd15} && !pfreal) begin
              rw_v = sq_idle; cflush = rw_v && rw_done && rw_ok; cflush_pc = c.pc;
            end else begin trap = 1; cflush = 1; cflush_pc = trap_vec; end
          end
        end
        else if (cr[i].bnc || cr[i].replay) begin stop = 1; if (i == 0) begin cflush = 1; cflush_pc = c.pc; end end
        else if ((c.fu == FU_BR || c.bt != BT_COND) && ncf == 2) stop = 1;
        else begin
          cv[i] = 1; nc = nc + 1; td_c = td_c + 1; if (c.last) ncl = ncl + 1;
          fp_fl |= cr[i].ff; fp_dirty |= (c.rdv && c.rd[6:5] == 2'b01) || |cr[i].ff;
          if (c.vset) begin vtw = 1; vtd = c.vt; end
          if (c.isv && c.fu != FU_ST) cvdirty = 1;
          if (c.isv && c.fu == FU_ST) begin tr_vs[i] = 1; cs_i[i] = c.sq[SQL-1:0]; end
          if (c.fu == FU_LD) cm_ld = cm_ld + 1;
          if (c.fu == FU_NONE && c.last) td_el = td_el + 1;
          if (c.fu == FU_ST) cm_st = cm_st + 1;
          if (c.fu == FU_BR) nbr = nbr + 1;
          if (c.fu == FU_BR || c.bt != BT_COND) begin
            train[ncf[0]] = '{1'b1, c.ftq, c.eofs, c.pc + (c.rvc ? 64'd0 : 64'd2), c.bt,
                              c.fu == FU_BR ? cr[i].taken : 1'b1, c.fu == FU_BR ? cr[i].tgt : c.ptgt, c.fu == FU_BR && cr[i].misp};
            ncf = ncf + 1;
          end
          if (c.fu == FU_SYS) begin
            stop = 1;
            // anything that can change how later instructions execute refetches them
            if ((sysop_t'(c.op[4:0]) inside {S_CSRRW, S_CSRRS, S_CSRRC} && (sysop_t'(c.op[4:0]) == S_CSRRW || c.instr[19:15] != 0))
                || sysop_t'(c.op[4:0]) inside {S_FENCEI, S_SFENCE, S_HFENCE} || (isys(c) && sysop_t'(c.op[4:0]) == S_CBO && !c.instr[22]) || (isser(c) && c.instr[6:0] == 7'h57 && c.instr[14:12] == 3'd7)) begin cflush = 1; cflush_pc = c.pc + 64'd4; end
            if (sysop_t'(c.op[4:0]) inside {S_MRET, S_SRET}) begin cflush = 1; cflush_pc = yret; end
          end
          tr_v[i] = c.last; tr_rdv[i] = c.rdv && c.rd < 7'd64; tr_pc[i] = c.pc; tr_instr[i] = c.instr; tr_rd[i] = c.rd[5:0]; tr_wd[i] = av[i];
          tr_sync[i] = c.fu == FU_SYS;
        end
      end else stop = 1;
    end
    cinstr = ncl;
    sv_cm = 0;
    for (int i = 0; i < CW; i++) if (cv[i] && cw[i].rob == sv_rob) sv_cm = 1;
  end
  assign tr_trap = trap; assign tr_int = trap_int; assign tr_cause = trap_int ? 5'(irq_cause) : cr[0].cause; assign tr_tval = cr[0].tval;
  always_ff @(posedge clk) begin
    cf <= cflush && !rst;
    cfd <= '{cflush && !rst, cflush_pc, ftq_head, 1'b0, BT_COND, 64'b0};
    if (cflush) begin
      cfd.ftq <= cw[nc == 0 ? 0 : 32'(nc) - 1].ftq;
    end
  end

  // ------------------------------------------------------------------ results to the reorder buffer
  localparam int NDN = NALU + 1 + 1 + NFP + 1 + 2*(NLD+1) + 2*NVX + 1 + 2;
  localparam int NFF = NFP + 1 + NVX + 1;
  localparam int NBN = NVX + NLD + 1;
  logic [NDN-1:0]  dn_v;  robid_t [NDN-1:0] dn_rob;
  logic [NFF-1:0]  ff_v;  robid_t [NFF-1:0] ff_rob;  logic [NFF-1:0][4:0] ff_d;
  logic [NBN-1:0]  bn_v;  robid_t [NBN-1:0] bn_rob;
  logic [NALU-1:0] br_v;  robid_t [NALU-1:0] br_rob;
  robid_t [1:0]    bq_rob;
  robid_t [NSTD-1:0] sd_rob;
  logic [NLD:0][4:0] lx_cause;
  always_comb begin
    int k;
    for (int p = 0; p < NALU; p++) begin br_v[p] = ex_alu[p] && !dead(ex[p].rob); br_rob[p] = ex[p].rob; dn_v[p] = br_v[p]; dn_rob[p] = ex[p].rob; end
    for (int p = 0; p < 2; p++) begin bq_v[p] = ex_v[p] && ex[p].fu == FU_BR && !dead(ex[p].rob); bq_rob[p] = ex[p].rob; bq_ck[p] = ex[p].ck; end
    k = NALU;
    dn_v[k] = m3_v && !dead(m3.rob);    dn_rob[k] = m3.rob;    k = k + 1;
    dn_v[k] = div_done && !div_kill;    dn_rob[k] = divu.rob;  k = k + 1;
    for (int p = 0; p < NFP; p++) begin
      dn_v[k] = f4_v[p] && !dead(f4[p].rob); dn_rob[k] = f4[p].rob; ff_v[p] = dn_v[k]; ff_rob[p] = f4[p].rob; ff_d[p] = f4_fl[p]; k = k + 1;
    end
    dn_v[k] = fdiv_done && !fdiv_kill;  dn_rob[k] = fdivu.rob; ff_v[NFP] = dn_v[k]; ff_rob[NFP] = fdivu.rob; ff_d[NFP] = fdiv_fl; k = k + 1;
    for (int p = 0; p <= NLD; p++) begin
      dn_v[k] = wb_v[p];  dn_rob[k] = wb_rob[p];  k = k + 1;
      dn_v[k] = mbn_v[p]; dn_rob[k] = mbn_rob[p]; k = k + 1;
      bn_v[NVX+p] = mbn_v[p]; bn_rob[NVX+p] = mbn_rob[p];
      lx_cause[p] = p == NLD ? (lx_pf[p] ? 5'd15 : 5'd7) : (lx_pf[p] ? 5'd13 : 5'd5);
    end
    for (int p = 0; p < NVX; p++) begin
      bn_v[p] = vbnc[p] && !dead(g[p][1].rob); bn_rob[p] = g[p][1].rob;
      dn_v[k] = g_v[p][2] && !vlong(g[p][2]) && !dead(g[p][2].rob); dn_rob[k] = g[p][2].rob; k = k + 1;
      dn_v[k] = g_v[p][4] && vlong(g[p][4]) && !dead(g[p][4].rob);  dn_rob[k] = g[p][4].rob;
      ff_v[NFP+1+p] = dn_v[k]; ff_rob[NFP+1+p] = g[p][4].rob; ff_d[NFP+1+p] = vfl4[p]; k = k + 1;
    end
    dn_v[k] = fr_done; dn_rob[k] = fr_u.rob; ff_v[NFF-1] = fr_done; ff_rob[NFF-1] = fr_u.rob; ff_d[NFF-1] = fr_fl; k = k + 1;
    for (int p = 0; p < 2; p++) begin dn_v[k] = sta_v[p]; dn_rob[k] = sta_rob[p]; k = k + 1; end
    for (int p = 0; p < NSTD; p++) sd_rob[p] = rs[p].rob;
  end
  rob #(.ND(NDN), .NF(NFF), .NB(NBN)) rob(.clk, .rst, .ren_go, .dqv, .dq, .need(need.gr), .rid, .ok(rob_ok), .gok(rob_gok), .ru, .dn_v, .dn_rob, .ff_v, .ff_rob, .ff_d, .br_v(bq_v), .br_taken(ex_taken[1:0]), .br_misp(bmis), .br_rob(bq_rob), .br_tgt(ex_tgt[1:0]),
    .lx_v, .lx_rob, .lx_tval, .lx_cause, .bn_v, .bn_rob, .viol_v, .viol_rob, .lost_v, .lost_rob, .sd_v, .sd_rob,
    .hd_v(y_fin), .hd_exc(y_exc), .hd_cause(y_cause), .hd_ffv(hop == S_VEC && !y_exc), .hd_ff(v_ffl),
    .hd_tval(y_mem ? ns_a : y_hv && !hlv_ill ? (y_exc ? ns_a : '0) : (hop == S_VEC && v_mexc) ? pm(v_tval, dctx) : y_exc ? 64'(hu.instr) : '0),
    .hc_v(rw_v && rw_done && rw_res[1]), .hc_cause(rw_res == 2'd3 ? cr[0].cause + 5'd8 : cr[0].cause == 5'd12 ? 5'd1 : cr[0].cause == 5'd13 ? 5'd5 : 5'd7),
    .nc, .cf, .kill, .rob_head, .rob_tail, .cwv, .cw, .cr);

  // ------------------------------------------------------------------ wake-up and state update
  always_comb begin
    wk_v = '0; wk_p = '0;
    for (int p = 0; p < NALU; p++) begin wk_v[p] = is_v[p] && is_u[p].rdv; wk_p[p] = is_u[p].pd; end
    wk_v[NALU] = ex_mul && ex[NALU].rdv;                  wk_p[NALU] = ex[NALU].pd;
    wk_v[NALU+1] = div_done && divu.rdv && !div_kill; wk_p[NALU+1] = divu.pd;
    for (int p = 0; p <= NLD; p++) begin wk_v[NALU+2+p] = wb_v[p] && wb_rdv[p]; wk_p[NALU+2+p] = wb_p[p]; end
    for (int p = 0; p < NFP; p++) begin wk_v[NALU+NLD+3+p] = f2_v[p] && f2[p].rdv; wk_p[NALU+NLD+3+p] = f2[p].pd; end
    wk_v[NWX-2] = fdiv_done && fdivu.rdv && !fdiv_kill; wk_p[NWX-2] = fdivu.pd;
    wk_v[NWX-1] = y_wr; wk_p[NWX-1] = hu.pd;
    for (int p = 0; p < NVX; p++) begin
      wk_v[NWX+p] = g_v[p][0] && g[p][0].rdv && !vlong(g[p][0]); wk_p[NWX+p] = g[p][0].pd;
      wk_v[NWS+p] = g_v[p][2] && g[p][2].rdv && vlong(g[p][2]);  wk_p[NWS+p] = g[p][2].pd;
    end
    wk_v[NW-1] = fr_done; wk_p[NW-1] = fr_u.pd;
    for (int p = 0; p <= NLD; p++) begin wk_v[NWS+NVX+p] = lw_v[p]; wk_p[NWS+NVX+p] = wb_p[p]; end
  end

  always_ff @(posedge clk)
    if (rst) begin
      sv_v <= 0; vser <= 0; solo <= 0; prdy <= '1; ftq_head <= 0;
    end else begin
      for (int w = 0; w < NW; w++) if (wk_v[w]) prdy[wk_p[w]] <= 1;

      if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i] && ru[i].rdv && !ru[i].mv) prdy[ru[i].pd] <= rk[i];
      if (cp_v) prdy[{1'b1, PRL'(cp_d)}] <= 1;
      for (int i = 0; i < CW; i++) if (cv[i]) ftq_head <= cw[i].ftq;

      // the serial vector instruction in flight, if any
      if (cf || (sv_v && kill.valid && younger(sv_rob, kill.rob))) sv_v <= 0;
      else if (sv_v && sv_cm) sv_v <= 0;
      else if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i] && isser(ru[i])) begin sv_v <= 1; sv_rob <= ru[i].rob; end
      if (trap) vser <= 0;
      else if (cflush && nc == 0 && cr[0].bnc && !cr[0].exc && cw[0].isv) vser <= 1;
      else for (int i = 0; i < CW; i++) if (cv[i] && isser(cw[i])) vser <= 0;
      // until something commits: that is the first of the two
      if (trap || |cv) solo <= 0;
      else if (cflush && cr[0].bnc && !cr[0].exc && !cw[0].isv) solo <= 1;
    end

  logic recov;                              // refilling after a squash
  always_ff @(posedge clk) recov <= !rst && (kill.valid || brd.valid || cf || (recov && !(|dqv)));
  always_comb begin
    td_n = '0;
    if (ren_go) for (int i = 0; i < DW; i++) td_n += 4'(dqv[i]);
    if (kill.valid || brd.valid || cf || (recov && !(|dqv))) td_why = 4'd1;
    else if (!(|dqv) || ren_go) td_why = ic_wait ? 4'd2 : 4'd3;                   // instruction cache; fetch bandwidth
    else if (!rob_ok) td_why = rob_gok ? 4'd14 : 4'd4;                             // the log of registers, or the groups
    else if (!iqi_rdy) td_why = 4'd5;
    else if (!iqm_rdy) td_why = 4'd6;
    else if (!iqs_rdy) td_why = 4'd7;
    else if (!iqf_rdy || !iqv_rdy || (sv_v && vecw) || !vn_ok) td_why = 4'd8;
    else if (!lq_ok) td_why = 4'd9;
    else if (!sq_ok) td_why = 4'd10;
    else td_why = !xr_ok ? 4'd11 : !regs_ok ? 4'd12 : 4'd13;                      // scalar registers, vector registers, checkpoints
  end
  assign ev[5] = kill.valid; assign ev[6] = |viol_v || |lost_v; assign ev[7] = cf;
  assign ev[8] = ren_go; assign ev[9] = |dqv && !ren_go; assign ev[10] = !(|dqv);
  assign ev[11] = !rob_ok; assign ev[12] = !(iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy);
  assign ev[13] = |dw_busy;                                                       // data page walk under way
  assign ev[14] = head_v && !cr[0].done_a && hu.fu == FU_LD;                      // the oldest instruction is a load without its data
  assign ev[15] = yst == Y_EX && hop == S_VEC;                                   // a vector instruction runs one element at a time
endmodule
