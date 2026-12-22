// core.sv - CDAWG out-of-order core: rename, reorder buffer, scheduling, execution, commit
//   fetch F2 F3 | IB/decode | rename+dispatch | select | operand read | execute | ... | commit
// Explicit renaming onto one physical register file.  Every branch takes a checkpoint of the
// rename map, so a misprediction recovers in one cycle, before the branch reaches commit.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module core import ooo_pkg::*; import cvw::*; (
  input  logic               clk, rst,
  input  logic [63:0]        reset_pc,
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
  output logic [3:0]         d_id,
  input  logic               d_rdy, dr_v,
  input  logic [3:0]         dr_id,
  input  logic [511:0]       dr_d,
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
  output logic [3:0]         tr_cause,
  output logic [63:0]        tr_tval,
  output logic               st_v,
  output logic [63:0]        st_addr, st_data,
  output logic [1:0]         st_size,
  output logic [63:0]        tr_satp,         // translation state the committing instructions ran under
  output logic [1:0]         tr_prv, tr_dprv,
  output logic               tr_vst,          // vector element store
  output logic [63:0]        tr_vsa, tr_vsd,
  output logic [1:0]         tr_vss,
  output logic [2:0]         td_n,            // for the stall breakdown: instructions dispatched, and why slots were lost
  output logic [3:0]         td_why,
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
  logic [2:0]     ibpop;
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
  logic           satp_wr, satp_mch, iw_v, dw_v, iw_busy, dw_busy, iw_fill, dw_fill, pw_v, pw_ack;
  xlen_t          iw_va, dw_va, pw_pa, pw_d;
  tlbe_t          tlb_e;
  ptw ptw(.clk, .rst, .flush(tlb_flush), .kill(satp_wr), .asid(satp[59:44]), .mode(satp[61:60]), .root(satp[43:0]), .pmpcfg, .pmpaddr, .ireq_v(iw_v), .dreq_v(dw_v), .ireq_va(iw_va),
          .dreq_va(dw_va), .ibusy(iw_busy), .dbusy(dw_busy), .ifill(iw_fill), .dfill(dw_fill), .fill(tlb_e), .m_v(pw_v), .m_pa(pw_pa),
          .m_ack(pw_ack), .m_d(pw_d));
  always_ff @(posedge clk) if (rst || cf) begin tr_satp <= satp; tr_prv <= prv; tr_dprv <= dctx.prv; end
  frontend fe(.clk, .rst, .reset_pc, .redir(fe_redir), .ftq_head, .train, .ib_out(ibo), .ib_v(ibv), .ib_pop(ibpop),
              .inval(ic_inval), .req_v(i_v), .req_addr(i_addr), .req_id(i_id), .req_rdy(i_rdy), .rsp_v(ir_v), .rsp_id(ir_id),
              .rsp_data(ir_d), .ctx(ictx), .pmpcfg, .pmpaddr, .tlb_flush, .tlb_fflt(cf), .tlb_fill(iw_fill), .tlb_e,
              .walk_v(iw_v), .walk_va(iw_va), .ic_wait, .ev_icmiss(ev[0]), .ev_f3redir(ev[1]));

  uop_t [DW-1:0]  du, dq;
  logic [DW-1:0]  dqv;
  logic           ren_go, dec_go;
  logic [1:0]     fs;
  logic [2:0]     frm;
  for (genvar i = 0; i < DW; i++) begin : dec
    logic [31:0] x; logic ill;
    rvcexp exp(.i(ibo[i].instr), .o(x), .ill);
    decoder d(.f(ibo[i]), .i(x), .ill, .fs, .frm, .u(du[i]));
  end
  assign dec_go = !(|dqv) || ren_go;
  always_comb begin ibpop = 0; if (dec_go) for (int i = 0; i < DW; i++) ibpop += 3'(ibv[i]); end
  always_ff @(posedge clk)
    if (rst || fe_redir.valid) dqv <= '0;
    else if (dec_go) begin dqv <= ibv; dq <= du; end

  // ------------------------------------------------------------------ rename state
  preg_t          rat [NAR], amt [NAR];
  preg_t          ck_rat [NCK][NAR];
  logic [PRL:0]   ck_fl [NCK];
  lqid_t          ck_lq [NCK];
  sqid_t          ck_sq [NCK];
  ckid_t          ck_head, ck_tail;
  preg_t          fl [NPR];                // free list ring; recovery just moves the head back
  logic [PRL:0]   fl_head, fl_tail, fl_chead;
  logic [NPR-1:0] prdy;
  lqid_t          lq_tail, lq_head;
  sqid_t          sq_tail, sq_head, sq_cp;

  // reorder buffer
  uop_t           rb [NROB];
  logic           rdone_a [NROB], rdone_b [NROB], rexc [NROB], rreplay [NROB], rmisp [NROB], rtaken [NROB];
  logic [3:0]     rcause [NROB];
  logic [4:0]     rff [NROB];               // floating-point flags
  xlen_t          rtval [NROB], rtgt [NROB];
  robid_t         rob_head, rob_tail;
  wire robid_t    rob_n = rob_tail - rob_head;

  logic           iqi_rdy, iqm_rdy, iqs_rdy, iqf_rdy;
  assign ren_go = |dqv && !cf && !kill.valid && !brd.valid && rob_n <= robid_t'(NROB - DW)
                  && (PRL+1)'(fl_tail - fl_head) >= (PRL+1)'(DW) && lqid_t'(lq_tail - lq_head) <= lqid_t'(NLQ - DW)
                  && sqid_t'(sq_tail - sq_head) <= sqid_t'(NSQ - DW) && ckid_t'(ck_tail - ck_head) <= ckid_t'(NCK - DW)
                  && iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy;

  uop_t [DW-1:0]  ru;
  preg_t          rat_n [NAR];
  preg_t          rat_k [DW][NAR];          // map after each instruction of the group
  logic [PRL:0]   flh_n, flh_k [DW];
  lqid_t          lqt_n, lqt_k [DW];
  sqid_t          sqt_n, sqt_k [DW];
  ckid_t          ckt_n;
  always_comb begin
    rat_n = rat; flh_n = fl_head; lqt_n = lq_tail; sqt_n = sq_tail; ckt_n = ck_tail;
    for (int i = 0; i < DW; i++) begin
      ru[i] = dq[i];
      ru[i].rob = rob_tail + robid_t'(i);
      ru[i].ps1 = rat_n[dq[i].rs1]; ru[i].ps2 = rat_n[dq[i].rs2]; ru[i].ps3 = rat_n[dq[i].rs3];
      ru[i].lq = lqt_n; ru[i].sq = sqt_n; ru[i].ck = ckt_n;
      ru[i].pd = '0; ru[i].pold = '0;
      if (dqv[i]) begin
        if (dq[i].rdv) begin
          ru[i].pd = fl[flh_n[PRL-1:0]]; ru[i].pold = rat_n[dq[i].rd];
          rat_n[dq[i].rd] = ru[i].pd; flh_n = flh_n + 1;
        end
        if (dq[i].fu == FU_LD) lqt_n = lqt_n + 1;
        if (dq[i].fu == FU_ST) sqt_n = sqt_n + 1;
        if (dq[i].fu == FU_BR) ckt_n = ckt_n + 1;
      end
      rat_k[i] = rat_n; flh_k[i] = flh_n; lqt_k[i] = lqt_n; sqt_k[i] = sqt_n;
    end
  end

  // ------------------------------------------------------------------ wakeup and issue
  localparam int NI = 5;                   // ALU0/BR ALU1/BR ALU2 ALU3/MUL DIV
  localparam int NW = NALU + 1 + 1 + (NLD + 1) + NFP + 1 + 1;
  logic  [NW-1:0]       wk_v;
  logic  [NLD-1:0]      sp_v, sp_bad;
  preg_t [NLD-1:0]      sp_p, sp_bp;
  preg_t [NW-1:0]       wk_p;
  logic  [DW-1:0]       er1, er2, er3, ev_i, ev_m, ev_s, ev_f;
  logic  [DW-1:0][NFP:0]  ep_f;
  logic  [DW-1:0][NI-1:0] ep_i;
  logic  [DW-1:0][NLD:0]  ep_m;
  logic  [DW-1:0][NSTD-1:0] ep_s;
  uop_t  [DW-1:0]       um, us;
  logic  [DW-1:0]       em1, es1;
  always_comb
    for (int i = 0; i < DW; i++) begin
      er1[i] = prdy[ru[i].ps1]; er2[i] = prdy[ru[i].ps2]; er3[i] = prdy[ru[i].ps3];
      for (int w = 0; w < NW; w++) if (wk_v[w]) begin
        if (wk_p[w] == ru[i].ps1) er1[i] = 1;
        if (wk_p[w] == ru[i].ps2) er2[i] = 1;
        if (wk_p[w] == ru[i].ps3) er3[i] = 1;
      end
      // a register allocated earlier in this group cannot be ready
      for (int j = 0; j < i; j++) if (dqv[j] && ru[j].rdv) begin
        if (ru[j].pd == ru[i].ps1) er1[i] = 0;
        if (ru[j].pd == ru[i].ps2) er2[i] = 0;
        if (ru[j].pd == ru[i].ps3) er3[i] = 0;
      end
      ev_i[i] = ren_go && dqv[i] && ru[i].fu inside {FU_ALU, FU_BR, FU_MUL, FU_DIV};
      ev_m[i] = ren_go && dqv[i] && ru[i].fu inside {FU_LD, FU_ST};
      ev_s[i] = ren_go && dqv[i] && ru[i].fu == FU_ST;
      ep_i[i] = ru[i].fu == FU_BR ? 5'b00011 : ru[i].fu == FU_MUL ? 5'b01000 : ru[i].fu == FU_DIV ? 5'b10000 : 5'b01111;
      ep_m[i] = ru[i].fu == FU_ST ? 3'b100 : 3'b011;
      ep_s[i] = '1;
      ev_f[i] = ren_go && dqv[i] && ru[i].fu inside {FU_FP, FU_FDIV};
      ep_f[i] = ru[i].fu == FU_FDIV ? 3'b100 : 3'b011;
      um[i] = ru[i]; um[i].ps2 = '0;                          // the address half of a memory operation
      us[i] = ru[i]; us[i].ps1 = ru[i].ps2; us[i].ps2 = '0;   // the data half of a store
      em1[i] = er1[i]; es1[i] = er2[i];
    end

  logic [DW-1:0]    wt_i, wt_m;
  always_comb for (int i = 0; i < DW; i++) begin
    wt_i[i] = dqv[i] && ru[i].fu inside {FU_ALU, FU_BR, FU_MUL, FU_DIV};
    wt_m[i] = dqv[i] && ru[i].fu inside {FU_LD, FU_ST};
  end
  logic [NI-1:0]    is_v;  uop_t [NI-1:0]   is_u;
  logic [NLD:0]     ms_v;  uop_t [NLD:0]    ms_u;
  logic [NSTD-1:0]  ss_v;  uop_t [NSTD-1:0] ss_u;
  logic [NLD:0]     ld_block;
  logic             div_ok;
  iq_split #(.N(QINT), .NP(NI), .NW(NW)) iqi(.clk, .rst, .want(wt_i), .flush_all(cf), .kill, .enq_v(ev_i), .enq(ru), .enq_r1(er1), .enq_r2(er2), .enq_r3('1),
    .enq_ports(ep_i), .ready(iqi_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok({div_ok, 4'b1111}), .iss_v(is_v), .iss(is_u));
  iq_split #(.N(QMEM), .NP(NLD+1), .NW(NW)) iqm(.clk, .rst, .want(wt_m), .flush_all(cf), .kill, .enq_v(ev_m), .enq(um), .enq_r1(em1), .enq_r2('1), .enq_r3('1),
    .enq_ports(ep_m), .ready(iqm_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(~ld_block), .iss_v(ms_v), .iss(ms_u));
  iq #(.N(QSTD), .NP(NSTD), .NW(NW)) iqs(.clk, .rst, .flush_all(cf), .kill, .enq_v(ev_s), .enq(us), .enq_r1(es1), .enq_r2('1), .enq_r3('1),
    .enq_ports(ep_s), .ready(iqs_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1), .iss_v(ss_v), .iss(ss_u));

  logic [NFP:0]     fs_v;  uop_t [NFP:0]    fs_u;
  logic             fdiv_ok;
  iq #(.N(QFP), .NP(NFP+1), .NW(NW)) iqf(.clk, .rst, .flush_all(cf), .kill, .enq_v(ev_f), .enq(ru), .enq_r1(er1), .enq_r2(er2), .enq_r3(er3),
    .enq_ports(ep_f), .ready(iqf_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok({fdiv_ok, 2'b11}), .iss_v(fs_v), .iss(fs_u));

  function automatic logic dead(input robid_t r); return cf || (kill.valid && younger(r, kill.rob)); endfunction

  // ------------------------------------------------------------------ operand read
  logic [NI-1:0]    rr_v;  uop_t [NI-1:0]   rr;
  logic [NLD:0]     rm_v;  uop_t [NLD:0]    rm;
  logic [NSTD-1:0]  rs_v;  uop_t [NSTD-1:0] rs;
  logic [NI-1:0]    ex_v;  uop_t [NI-1:0]   ex;
  xlen_t [NI-1:0]   ex_a, ex_b;
  xlen_t [NALU-1:0] ex_y;
  xlen_t            prf [NPR];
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
  logic [NALU-1:0] ex_alu;                 // ALU or branch result this cycle
  always_comb for (int p = 0; p < NALU; p++) ex_alu[p] = ex_v[p] && ex[p].fu inside {FU_ALU, FU_BR};

  localparam int FRP = 2*NI + (NLD+1) + NSTD;         // first floating-point read port
  localparam int NRP = FRP + 3*(NFP+1);
  preg_t [NRP-1:0] rp;
  xlen_t [NRP-1:0] rv;
  always_comb begin
    for (int p = 0; p < NI; p++) begin rp[2*p] = rr[p].ps1; rp[2*p+1] = rr[p].ps2; end
    for (int p = 0; p <= NLD; p++) rp[2*NI+p] = rm[p].ps1;
    for (int p = 0; p < NSTD; p++) rp[2*NI+NLD+1+p] = rs[p].ps1;
    for (int p = 0; p <= NFP; p++) begin rp[FRP+3*p] = rf[p].ps1; rp[FRP+3*p+1] = rf[p].ps2; rp[FRP+3*p+2] = rf[p].ps3; end
    for (int r = 0; r < NRP; r++) begin
      rv[r] = prf[rp[r]];
      for (int p = 0; p < NALU; p++) if (ex_alu[p] && ex[p].rdv && ex[p].pd == rp[r]) rv[r] = ex_y[p];
      if (m3_v && m3.rdv && m3.pd == rp[r]) rv[r] = m3_y;
      for (int p = 0; p < NFP; p++) if (f4_v[p] && f4[p].rdv && f4[p].pd == rp[r]) rv[r] = f4_y[p];
      if (rp[r] == '0) rv[r] = '0;
    end
  end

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
  mulpipe mul(.clk, .op(ex[3].op[3:0]), .w(ex[3].w), .a(ex_a[3]), .b(ex_b[3]), .y(m3_y));
  wire ex_mul = ex_v[3] && ex[3].fu == FU_MUL;
  always_ff @(posedge clk) begin
    m2_v <= ex_mul && !dead(ex[3].rob) && !rst; m2 <= ex[3];
    m3_v <= m2_v && !dead(m2.rob) && !rst;      m3 <= m2;
  end
  uop_t  divu; xlen_t div_y; logic div_busy, div_done, div_kill;
  assign div_kill = cf || (kill.valid && younger(divu.rob, kill.rob));
  assign div_ok = !div_busy && !rr_v[4] && !ex_v[4];
  divider div(.clk, .rst, .start(ex_v[4] && !dead(ex[4].rob)), .kill(div_kill && div_busy), .op(ex[4].op[3:0]), .w(ex[4].w),
              .a(ex_a[4]), .b(ex_b[4]), .busy(div_busy), .done(div_done), .ack(1'b1), .y(div_y));
  always_ff @(posedge clk) if (ex_v[4]) divu <= ex[4];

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
  for (genvar p = 0; p < NFP; p++) begin : fps
    fpipe fp(.clk, .rst, .frm, .instr(rf[p].instr), .a(fx_a[p]), .b(fx_b[p]), .c(fx_c[p]), .y(f4_y[p]), .fl(f4_fl[p]));
  end
  uop_t  fdivu; xlen_t fdiv_y; logic [4:0] fdiv_fl; logic fdiv_busy, fdiv_done, fdiv_kill;
  assign fdiv_kill = cf || (kill.valid && younger(fdivu.rob, kill.rob));
  assign fdiv_ok = !fdiv_busy && !rf_v[NFP] && !fx_v[NFP];
  fdivpipe fdiv(.clk, .rst, .start(fx_v[NFP] && !dead(fx[NFP].rob)), .kill(fdiv_kill && fdiv_busy), .frm, .instr(fx[NFP].instr),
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
  logic  [NLD:0] wb_v, wb_rdv, lx_v, lx_pf;  preg_t [NLD:0] wb_p;  xlen_t [NLD:0] wb_d, lx_tval;  robid_t [NLD:0] wb_rob, lx_rob;
  logic          sta_v;  robid_t sta_rob;
  logic  [1:0]   viol_v; robid_t [1:0] viol_rob;
  logic  [3:0]   cm_ld, cm_st;
  logic          ns_v, ns_done, ns_exc, clean_v, clean_done, sq_idle, io_busy;
  logic  [3:0]   ns_cause;
  xlen_t         sa, sb, ns_rd;
  uop_t          hu;                                    // instruction at the head
  wire sysop_t   hop = sysop_t'(hu.op[3:0]);
  logic          vm_v, vm_we, vm_chk;  logic [1:0] vm_size;  xlen_t vm_a, vm_wd;     // vector element access
  sqid_t [NSTD-1:0] sd_sq;  xlen_t [NSTD-1:0] sd_d;  logic [NSTD-1:0] sd_v;
  logic [DW-1:0] al_v;
  always_comb begin
    for (int p = 0; p < NSTD; p++) begin sd_v[p] = rs_v[p] && !dead(rs[p].rob); sd_sq[p] = rs[p].sq; sd_d[p] = rv[2*NI+NLD+1+p]; end
    al_v = dqv;
  end
  lsu lsu(.clk, .rst, .nopf, .cf, .kill, .rob_head, .al_go(ren_go), .al_v, .al(ru), .sq_tail,
    .rl_v(rm_v[NLD-1:0]), .rl(rm[NLD-1:0]), .rl_a(rv[2*NI +: NLD]), .rs_v(rm_v[NLD]), .rs(rm[NLD]), .rs_a(rv[2*NI+NLD]),
    .sd_v, .sd_sq, .sd_d, .ld_block, .wb_v, .wb_rdv, .wb_p, .wb_d, .sp_v, .sp_p, .sp_bad, .sp_bp, .wb_rob, .sta_v, .sta_rob, .lx_v, .lx_rob, .lx_tval, .lx_pf, .ctx(dctx), .pmpcfg, .pmpaddr, .tlb_flush,
    .tlb_fill(dw_fill), .walk_busy(dw_busy), .tlb_e, .walk_v(dw_v), .walk_va(dw_va), .pw_v, .pw_pa, .pw_ack, .pw_d,
    .viol_v, .viol_rob, .cm_ld, .cm_st, .lq_head, .sq_head, .sq_cp, .ns_v, .ns_op(hop == S_VEC ? (vm_we ? S_VST : S_VLD) : hop), .ns_chk(hop == S_VEC && vm_chk), .ns_f5(hop == S_VEC ? 5'b11111 : hu.instr[31:27]),
    .ns_size(hop == S_VEC ? vm_size : hu.msize), .ns_addr(hop == S_VEC ? vm_a : sa), .ns_wd(hop == S_VEC ? vm_wd : sb), .ns_done, .ns_exc, .ns_cause, .ns_rd, .clean_v, .clean_done, .sq_idle, .io_busy,
    .io_v, .io_we, .io_addr, .io_wd, .io_size, .io_ack, .io_rd, .l2_v(d_v), .l2_we(d_we), .l2_line(d_line), .l2_wd(d_wd),
    .l2_id(d_id), .l2_rdy(d_rdy), .f_v(dr_v), .f_id(dr_id), .f_d(dr_d), .f_rdy(dr_rdy), .ev_dmiss(ev[2]), .ev_pf(ev[3]), .ev_fwd(ev[4]),
    .vs_v(tr_vst), .vs_a(tr_vsa), .vs_d(tr_vsd), .vs_s(tr_vss), .dr_v(st_v), .dr_addr(st_addr), .dr_data(st_data), .dr_size(st_size));

  // ------------------------------------------------------------------ system operations, run at the head
  typedef enum logic [1:0] {Y_IDLE, Y_EX, Y_DONE} yst_t;
  yst_t        yst;
  logic        y_fin, y_exc, y_wr;
  logic [3:0]  y_cause;
  xlen_t       y_d;
  logic        csr_ill, mret_ill, sret_ill, wfi_ill, sfence_ill, irq, trap, trap_int, irq_take;
  logic [3:0]  irq_cause;
  xlen_t       csr_rd, trap_vec, ret_pc;
  wire         y_csr = hop inside {S_CSRRW, S_CSRRS, S_CSRRC};
  wire         y_mem = hop inside {S_LR, S_SC, S_AMO};
  wire         y_wen = hop == S_CSRRW || hu.instr[19:15] != 0;
  // earlier stores may hold page-table entries, so satp waits for them
  wire         y_csrgo = hu.instr[31:20] != 12'h180 || sq_idle;
  // entries are tagged with the address space, so changing satp invalidates nothing unless the mode changes
  always_comb begin
    tlb_flush = '0;
    if (satp_mch) tlb_flush.v = 1;
    else if (yst == Y_EX && hop == S_SFENCE && y_fin && !y_exc && hu.instr[31:25] != 7'h0c)
      tlb_flush = '{1'b1, hu.instr[19:15] != 0, sa[56:12], hu.instr[24:20] != 0, sb[15:0]};
  end
  wire         head_v = rob_n != 0;
  wire [ROBL-1:0] hi = rob_head[ROBL-1:0];
  assign hu = rb[hi];
  assign ns_v = yst == Y_EX && (y_mem || vm_v);
  logic        v_fin, v_exc, v_mexc, v_dirty, vcw, vxsat;
  logic [3:0]  v_cause;
  logic [4:0]  v_ffl;
  logic [1:0]  vs, vxrm;
  logic [6:0]  vstart;
  xlen_t       v_rd, v_tval, vcd, vl, vtype;
  vec vec(.clk, .rst, .go(yst == Y_EX && hop == S_VEC), .i(hu.instr), .x1(sa), .x2(sb), .von(vs != 0), .fon(fs != 0), .frm, .ffl(v_ffl), .fin(v_fin), .exc(v_exc), .memexc(v_mexc),
    .cause(v_cause), .rd(v_rd), .tval(v_tval), .dirty(v_dirty), .cw(vcw), .ca(hu.instr[31:20]), .cd(vcd), .vl_r(vl), .vtype_r(vtype), .vstart, .vxrm,
    .vxsat, .m_v(vm_v), .m_we(vm_we), .m_chk(vm_chk), .m_size(vm_size), .m_a(vm_a), .m_wd(vm_wd), .m_done(ns_done), .m_exc(ns_exc), .m_cause(ns_cause), .m_rd(ns_rd));
  assign clean_v = yst == Y_EX && hop == S_FENCEI && sq_idle;
  always_comb begin
    y_fin = 0; y_exc = 0; y_cause = 4'd2; y_d = csr_rd;
    if (yst == Y_EX) case (hop)
      S_CSRRW, S_CSRRS, S_CSRRC: begin y_fin = y_csrgo; y_exc = csr_ill; end
      S_MRET:   begin y_fin = 1; y_exc = mret_ill; end
      S_SRET:   begin y_fin = 1; y_exc = sret_ill; end
      S_WFI:    begin y_fin = 1; y_exc = wfi_ill; end
      S_SFENCE: begin y_fin = sq_idle; y_exc = hu.instr[31:25] == 7'h0c ? prv == 2'd0 : sfence_ill; end
      S_FENCE:  y_fin = sq_idle;
      S_FENCEI: y_fin = clean_done;
      S_VEC:    begin y_fin = v_fin; y_exc = v_exc; y_cause = v_cause; y_d = v_rd; end
      default:  begin y_fin = ns_done; y_exc = ns_exc; y_cause = ns_cause; y_d = ns_rd; end
    endcase
    y_wr = y_fin && !y_exc && hu.rdv;
  end
  xlen_t yret;
  always_ff @(posedge clk) begin
    ic_inval <= yst == Y_EX && hop == S_FENCEI && clean_done && !rst;
    if (rst || cf) yst <= Y_IDLE;
    else case (yst)
      Y_IDLE: if (head_v && hu.fu == FU_SYS && !rdone_a[hi] && !irq_take && !trap) begin
                yst <= Y_EX; sa <= hu.ps1 == 0 ? '0 : prf[hu.ps1]; sb <= hu.ps2 == 0 ? '0 : prf[hu.ps2];
              end
      Y_EX:   if (y_fin) begin yst <= Y_DONE; yret <= ret_pc; end
      default: yst <= Y_IDLE;
    endcase
  end
  logic [3:0] cinstr;
  logic [4:0] fp_fl;
  logic       fp_dirty;
  csr csr(.clk, .rst, .acc(yst == Y_EX && y_csr && y_csrgo), .addr(hu.instr[31:20]), .op(hop == S_CSRRW ? 2'd0 : hop == S_CSRRS ? 2'd1 : 2'd2),
    .wen(y_wen), .wdata(hu.instr[14] ? 64'(hu.instr[19:15]) : sa), .rdata(csr_rd), .illegal(csr_ill),
    .trap, .trap_int, .trap_cause(trap_int ? irq_cause : rcause[hi]), .trap_pc(hu.pc), .trap_val(trap_int ? '0 : rtval[hi]), .trap_vec,
    .mret(yst == Y_EX && hop == S_MRET && !mret_ill), .sret(yst == Y_EX && hop == S_SRET && !sret_ill), .ret_pc,
    .mret_ill, .sret_ill, .wfi_ill, .sfence_ill, .ninstr(cinstr), .fp_fl, .fp_dirty, .fs, .frm, .vs, .v_dirty, .vcw, .vcd, .vl, .vtype, .vstart, .vxrm, .vxsat, .ictx, .dctx, .satp, .pmpcfg, .pmpaddr, .satp_wr, .satp_mch, .prv, .mtip, .msip, .meip, .seip, .mtime, .irq, .irq_cause);

  // ------------------------------------------------------------------ commit
  assign irq_take = irq && head_v && !cf && !rdone_a[hi] && yst == Y_IDLE && !io_busy && !io_v;
  logic [3:0]     nc, nbr;
  logic [CW-1:0]  cv;
  logic           cflush, pfretry, pfagain;
  always_ff @(posedge clk) if (rst || trap || nc != 0) pfagain <= 0; else if (pfretry) pfagain <= 1;
  xlen_t          cflush_pc;
  always_comb begin
    logic stop; logic [2:0] ncf;
    cv = '0; nc = 0; cm_ld = 0; cm_st = 0; nbr = 0; ncf = 0; trap = 0; trap_int = 0; cflush = 0; pfretry = 0; cflush_pc = '0; train = '0;
    stop = cf; fp_fl = '0; fp_dirty = 0;
    tr_v = '0; tr_rdv = '0; tr_pc = '0; tr_wd = '0; tr_instr = '0; tr_rd = '0; tr_sync = '0;
    if (irq_take) begin trap = 1; trap_int = 1; cflush = 1; cflush_pc = trap_vec; stop = 1; end
    for (int i = 0; i < CW; i++) begin
      logic [ROBL-1:0] x; uop_t c;
      x = ROBL'(rob_head + robid_t'(i)); c = rb[x];
      // instructions past a branch that is being recovered this cycle are on the wrong path
      if (!stop && robid_t'(i) < rob_n && rdone_a[x] && rdone_b[x] && !(kill.valid && younger(c.rob, kill.rob))) begin
        if (rexc[x]) begin
          stop = 1;
          if (i == 0) begin
            // A page fault is taken only if it happens again after older stores have reached the cache:
            // one of them may just have made the page valid.
            if (rcause[x] inside {4'd12, 4'd13, 4'd15} && !pfagain) begin
              if (sq_idle) begin pfretry = 1; cflush = 1; cflush_pc = c.pc; end
            end else begin trap = 1; cflush = 1; cflush_pc = trap_vec; end
          end
        end
        else if (rreplay[x]) begin stop = 1; if (i == 0) begin cflush = 1; cflush_pc = c.pc; end end
        else if ((c.fu == FU_BR || c.bt != BT_COND) && ncf == 2) stop = 1;
        else begin
          cv[i] = 1; nc = nc + 1;
          fp_fl |= rff[x]; fp_dirty |= (c.rdv && c.rd[5]) || |rff[x];
          if (c.fu == FU_LD) cm_ld = cm_ld + 1;
          if (c.fu == FU_ST) cm_st = cm_st + 1;
          if (c.fu == FU_BR) nbr = nbr + 1;
          if (c.fu == FU_BR || c.bt != BT_COND) begin
            train[ncf[0]] = '{1'b1, c.ftq, c.eofs, c.pc + (c.rvc ? 64'd0 : 64'd2), c.bt,
                              c.fu == FU_BR ? rtaken[x] : 1'b1, c.fu == FU_BR ? rtgt[x] : c.ptgt, c.fu == FU_BR && rmisp[x]};
            ncf = ncf + 1;
          end
          if (c.fu == FU_SYS) begin
            stop = 1;
            // anything that can change how later instructions execute refetches them
            if ((sysop_t'(c.op[3:0]) inside {S_CSRRW, S_CSRRS, S_CSRRC} && (sysop_t'(c.op[3:0]) == S_CSRRW || c.instr[19:15] != 0))
                || sysop_t'(c.op[3:0]) inside {S_FENCEI, S_SFENCE}) begin cflush = 1; cflush_pc = c.pc + 64'd4; end
            if (sysop_t'(c.op[3:0]) inside {S_MRET, S_SRET}) begin cflush = 1; cflush_pc = yret; end
          end
          tr_v[i] = 1; tr_rdv[i] = c.rdv; tr_pc[i] = c.pc; tr_instr[i] = c.instr; tr_rd[i] = c.rd; tr_wd[i] = prf[c.pd];
          tr_sync[i] = c.fu == FU_SYS;
        end
      end else stop = 1;
    end
    cinstr = nc;
  end
  assign tr_trap = trap; assign tr_int = trap_int; assign tr_cause = trap_int ? irq_cause : rcause[hi]; assign tr_tval = rtval[hi];
  always_ff @(posedge clk) begin
    cf <= cflush && !rst;
    cfd <= '{cflush && !rst, cflush_pc, ftq_head, 1'b0, BT_COND, 64'b0};
    if (cflush) begin
      logic [ROBL-1:0] x;
      x = nc == 0 ? hi : ROBL'(rob_head + robid_t'(nc) - 1'b1);
      cfd.ftq <= rb[x].ftq;
    end
  end

  // ------------------------------------------------------------------ state update
  always_comb begin
    wk_v = '0; wk_p = '0;
    for (int p = 0; p < NALU; p++) begin wk_v[p] = is_v[p] && is_u[p].rdv && is_u[p].fu != FU_MUL; wk_p[p] = is_u[p].pd; end
    wk_v[NALU] = ex_mul && ex[3].rdv;                wk_p[NALU] = ex[3].pd;
    wk_v[NALU+1] = div_done && divu.rdv && !div_kill; wk_p[NALU+1] = divu.pd;
    for (int p = 0; p <= NLD; p++) begin wk_v[NALU+2+p] = wb_v[p] && wb_rdv[p]; wk_p[NALU+2+p] = wb_p[p]; end
    for (int p = 0; p < NFP; p++) begin wk_v[NALU+NLD+3+p] = f2_v[p] && f2[p].rdv; wk_p[NALU+NLD+3+p] = f2[p].pd; end
    wk_v[NW-2] = fdiv_done && fdivu.rdv && !fdiv_kill; wk_p[NW-2] = fdivu.pd;
    wk_v[NW-1] = y_wr; wk_p[NW-1] = hu.pd;
  end

  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < NAR; i++) begin rat[i] <= preg_t'(i); amt[i] <= preg_t'(i); end
      for (int i = 0; i < NPR; i++) begin fl[i] <= preg_t'(i + NAR); prf[i] <= '0; end
      fl_head <= 0; fl_chead <= 0; fl_tail <= (PRL+1)'(NPR - NAR); prdy <= '1;
      ck_head <= 0; ck_tail <= 0; lq_tail <= 0; sq_tail <= 0; rob_head <= 0; rob_tail <= 0; ftq_head <= 0;
    end else begin
      logic [PRL:0] ft, fc;
      // results
      for (int p = 0; p < NALU; p++) if (ex_alu[p] && !dead(ex[p].rob)) begin
        if (ex[p].rdv) prf[ex[p].pd] <= ex_y[p];
        rdone_a[ex[p].rob[ROBL-1:0]] <= 1;
        rtaken[ex[p].rob[ROBL-1:0]] <= ex_taken[p]; rtgt[ex[p].rob[ROBL-1:0]] <= ex_tgt[p];
        if (p < 2) rmisp[ex[p].rob[ROBL-1:0]] <= bmis[p];
      end
      if (m3_v && !dead(m3.rob)) begin if (m3.rdv) prf[m3.pd] <= m3_y; rdone_a[m3.rob[ROBL-1:0]] <= 1; end
      if (div_done && !div_kill) begin if (divu.rdv) prf[divu.pd] <= div_y; rdone_a[divu.rob[ROBL-1:0]] <= 1; end
      for (int p = 0; p < NFP; p++) if (f4_v[p] && !dead(f4[p].rob)) begin
        if (f4[p].rdv) prf[f4[p].pd] <= f4_y[p];
        rdone_a[f4[p].rob[ROBL-1:0]] <= 1; rff[f4[p].rob[ROBL-1:0]] <= f4_fl[p];
      end
      if (fdiv_done && !fdiv_kill) begin
        if (fdivu.rdv) prf[fdivu.pd] <= fdiv_y;
        rdone_a[fdivu.rob[ROBL-1:0]] <= 1; rff[fdivu.rob[ROBL-1:0]] <= fdiv_fl;
      end
      for (int p = 0; p <= NLD; p++) begin
        if (wb_v[p]) begin if (wb_rdv[p]) prf[wb_p[p]] <= wb_d[p]; rdone_a[wb_rob[p][ROBL-1:0]] <= 1; end
        if (lx_v[p]) begin
          rdone_a[lx_rob[p][ROBL-1:0]] <= 1; rexc[lx_rob[p][ROBL-1:0]] <= 1; rtval[lx_rob[p][ROBL-1:0]] <= lx_tval[p];
          rcause[lx_rob[p][ROBL-1:0]] <= p == NLD ? (lx_pf[p] ? 4'd15 : 4'd7) : (lx_pf[p] ? 4'd13 : 4'd5);
        end
      end
      if (sta_v) rdone_a[sta_rob[ROBL-1:0]] <= 1;
      for (int p = 0; p < NSTD; p++) if (sd_v[p]) rdone_b[rs[p].rob[ROBL-1:0]] <= 1;
      for (int p = 0; p < 2; p++) if (viol_v[p]) rreplay[viol_rob[p][ROBL-1:0]] <= 1;
      if (y_fin) begin
        rdone_a[hi] <= 1; rexc[hi] <= y_exc; rcause[hi] <= y_cause;
        if (hop == S_VEC && !y_exc) rff[hi] <= v_ffl;
        rtval[hi] <= y_mem ? sa : (hop == S_VEC && v_mexc) ? v_tval : y_exc ? 64'(hu.instr) : '0;
        if (y_wr) prf[hu.pd] <= y_d;
      end
      for (int w = 0; w < NW; w++) if (wk_v[w]) prdy[wk_p[w]] <= 1;

      // rename and dispatch
      if (ren_go) begin
        logic [2:0] n;
        n = 0;
        rat <= rat_n; fl_head <= flh_n; lq_tail <= lqt_n; sq_tail <= sqt_n; ck_tail <= ckt_n;
        for (int i = 0; i < DW; i++) if (dqv[i]) begin
          logic [ROBL-1:0] x;
          x = ru[i].rob[ROBL-1:0]; n = n + 1;
          rb[x] <= ru[i];
          rdone_a[x] <= ru[i].fu == FU_NONE; rdone_b[x] <= ru[i].fu != FU_ST;
          rexc[x] <= ru[i].exc; rcause[x] <= ru[i].cause; rreplay[x] <= 0; rmisp[x] <= 0; rff[x] <= 0;
          rtval[x] <= ru[i].cause == 4'd2 ? 64'(ru[i].imm) : ru[i].cause inside {4'd1, 4'd12} ? ru[i].pc + 64'(ru[i].imm) : ru[i].cause == 4'd3 ? ru[i].pc : '0;
          if (ru[i].rdv) prdy[ru[i].pd] <= 0;
          if (ru[i].fu == FU_BR) begin
            ck_rat[ru[i].ck[CKL-1:0]] <= rat_k[i]; ck_fl[ru[i].ck[CKL-1:0]] <= flh_k[i];
            ck_lq[ru[i].ck[CKL-1:0]] <= lqt_k[i]; ck_sq[ru[i].ck[CKL-1:0]] <= sqt_k[i];
          end
        end
        rob_tail <= rob_tail + robid_t'(n);
      end

      // commit
      ft = fl_tail; fc = fl_chead;
      for (int i = 0; i < CW; i++) if (cv[i]) begin
        logic [ROBL-1:0] x;
        x = ROBL'(rob_head + robid_t'(i));
        ftq_head <= rb[x].ftq;
        if (rb[x].rdv) begin amt[rb[x].rd] <= rb[x].pd; fl[ft[PRL-1:0]] <= rb[x].pold; ft = ft + 1; fc = fc + 1; end
      end
      fl_tail <= ft; fl_chead <= fc;
      rob_head <= rob_head + robid_t'(nc);
      ck_head <= ck_head + ckid_t'(nbr);

      // recovery
      if (cf) begin
        rat <= amt; fl_head <= fl_chead; rob_tail <= rob_head; lq_tail <= lq_head; sq_tail <= sq_cp; ck_tail <= ck_head;
      end else if (kill.valid) begin
        rat <= ck_rat[brd_ck[CKL-1:0]]; fl_head <= ck_fl[brd_ck[CKL-1:0]]; rob_tail <= kill.rob + 1;
        lq_tail <= ck_lq[brd_ck[CKL-1:0]]; sq_tail <= ck_sq[brd_ck[CKL-1:0]]; ck_tail <= brd_ck + 1;
      end
    end

  logic recov;                              // refilling after a squash
  always_ff @(posedge clk) recov <= !rst && (kill.valid || brd.valid || cf || (recov && !(|dqv)));
  always_comb begin
    td_n = '0;
    if (ren_go) for (int i = 0; i < DW; i++) td_n += 3'(dqv[i]);
    if (kill.valid || brd.valid || cf || (recov && !(|dqv))) td_why = 4'd1;
    else if (!(|dqv) || ren_go) td_why = ic_wait ? 4'd2 : 4'd3;                   // instruction cache; fetch bandwidth
    else if (rob_n > robid_t'(NROB - DW)) td_why = 4'd4;
    else if (!iqi_rdy) td_why = 4'd5;
    else if (!iqm_rdy) td_why = 4'd6;
    else if (!iqs_rdy) td_why = 4'd7;
    else if (!iqf_rdy) td_why = 4'd8;
    else if (lqid_t'(lq_tail - lq_head) > lqid_t'(NLQ - DW)) td_why = 4'd9;
    else if (sqid_t'(sq_tail - sq_head) > sqid_t'(NSQ - DW)) td_why = 4'd10;
    else td_why = 4'd11;                                                          // registers or checkpoints
  end
  assign ev[5] = kill.valid; assign ev[6] = |viol_v; assign ev[7] = cf;
  assign ev[8] = ren_go; assign ev[9] = |dqv && !ren_go; assign ev[10] = !(|dqv);
  assign ev[11] = rob_n > robid_t'(NROB - DW); assign ev[12] = !(iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy);
  assign ev[15:13] = '0;
endmodule

// Compressed-instruction expansion, reusing Wally's decompressor
module rvcexp import cvw::*; (input logic [31:0] i, output logic [31:0] o, output logic ill);
  `include "config.vh"
  `include "parameter-defs.vh"
  decompress #(P) d(.InstrRawD(i), .InstrD(o), .IllegalCompInstrD(ill));
endmodule
