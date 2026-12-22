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
  output logic [4:0]         d_id,
  output logic               d_fl, d_inv,
  input  logic               d_fdone,
  input  logic               d_rdy, dr_v,
  input  logic [4:0]         dr_id,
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
  output logic [4:0]         tr_cause,
  output logic [63:0]        tr_tval,
  output logic               st_v,
  output logic [63:0]        st_addr, st_data,
  output logic [1:0]         st_size,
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
          .m_v(pw_v), .m_pa(pw_pa), .m_ack(pw_ack), .m_d(pw_d), .m_we(pw_we), .m_wd(pw_wd), .rv(rw_v), .rva(rtval[hi]), .racc(rw_acc), .rctx(rw_ctx),
          .rdone(rw_done), .rres(rw_res), .rgpa(rw_gpa), .rimp(rw_imp));
  always_ff @(posedge clk) if (rst || cf) begin
    tr_satp <= satp; tr_vsatp <= vsatp; tr_hgatp <= hgatp; tr_prv <= prv; tr_dprv <= dctx.prv; tr_virt <= virt; tr_dvirt <= dctx.v; tr_dpmm <= dctx.pmm;
  end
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
    logic [31:0] x, xe; logic ill, ille;
    wire cmop = ibo[i].rvc && (ibo[i].instr[15:0] & 16'hf8ff) == 16'h6081;           // c.mop.n does nothing
    rvcexp exp(.i(ibo[i].instr), .o(xe), .ill(ille));
    assign x = cmop ? 32'h13 : xe; assign ill = ille && !cmop;
    decoder d(.f(ibo[i]), .i(x), .ill, .fs, .frm, .u(du[i]));
  end
  assign dec_go = !(|dqv) || ren_go;

  // Vector instructions are split into 128-bit operations here.  vtype is followed in program order at decode;
  // vsetvl with a register, and anything else the pipes cannot do, goes to the serial unit at the head of the ROB.
  logic [1:0]          vs;
  logic [6:0]          vstart;
  logic [8:0]          dvt, dvt_n, avt;                // {vill, vtype}: at decode, next, committed
  logic [8:0]          vtc [DW+1];
  logic [2:0]          csub, csub_n;                   // operations of the oldest instruction already sent on
  logic                vser;                           // an operation gave up: run its instruction serially
  uop_t                vb [DW];
  logic                vf [DW], vset [DW], vd0 [DW], vrd1 [DW], vk2 [DW];
  logic [3:0]          vn [DW];
  logic [1:0]          vhd [DW], vh1 [DW], vh2 [DW];
  assign vtc[0] = dvt;
  for (genvar i = 0; i < DW; i++) begin : vdc
    logic [7:0] vto;
    vdec vd(.u(du[i]), .vt(vtc[i][7:0]), .vill(vtc[i][8]), .von(vs != 0), .fon(fs != 0), .don(dot_en), .slow(vser || vstart != 0), .und(vund), .frm, .fast(vf[i]), .n(vn[i]),
            .vto, .b(vb[i]), .hd(vhd[i]), .h1(vh1[i]), .h2(vh2[i]), .d0(vd0[i]), .rd1(vrd1[i]), .isset(vset[i]), .k2(vk2[i]));
    assign vtc[i+1] = vf[i] && vset[i] ? {1'b0, vto} : vtc[i];
  end
  uop_t [DW-1:0]  cu;
  logic [DW-1:0]  cuv;
  always_comb begin
    logic [2:0] ci, ck; logic stop;
    ci = 0; ck = csub; stop = 0; cu = du; cuv = '0; dvt_n = dvt;
    for (int q = 0; q < DW; q++)
      if (!stop && ci < 3'(DW) && ibv[ci]) begin
        uop_t r;
        cuv[q] = 1;
        r = vf[ci] ? vb[ci] : du[ci];
        r.vt = vtc[ci+1][7:0]; r.vill = vtc[ci+1][8]; r.vset = vf[ci] && vset[ci];
        dvt_n = vtc[ci+1];
        if (vf[ci]) begin
          r.vk = ck; r.first = ck == 0; r.last = 4'(ck) + 4'd1 == vn[ci];
          if (vset[ci]) begin if (!r.last || !du[ci].rdv) r.rd = areg_t'(AVL); end
          else begin
            if (r.vlst) r.imm = 32'(ck) << 4;
            if (r.rd[6]) r.rd = r.rd + (vd0[ci] ? 7'd0 : 7'(ck >> vhd[ci]));
            if (r.rs2[6] && !vk2[ci]) r.rs2 = r.rs2 + 7'(ck >> vh2[ci]);
            if (r.rs1[6]) r.rs1 = vrd1[ci] && ck != 0 ? r.rd : r.rs1 + (vrd1[ci] ? 7'd0 : 7'(ck >> vh1[ci]));
            if (r.rdv && r.rd[6] && !r.vnold) r.rs3 = r.rd;
          end
        end
        cu[q] = r;
        if (r.last) begin ci = ci + 1; ck = 0; end else ck = ck + 1;
        if (r.fu == FU_SYS && sysop_t'(r.op[4:0]) == S_VEC) stop = 1;       // what follows waits for it at rename
      end
    ibpop = dec_go ? ci : 3'd0; csub_n = ck;
  end
  logic [8:0] ck_vt [NCK];
  always_ff @(posedge clk)
    if (rst) begin csub <= 0; dvt <= 9'h100; end
    else if (fe_redir.valid) begin csub <= 0; dvt <= cf ? avt : ck_vt[brd_ck[CKL-1:0]]; end
    else if (dec_go) begin csub <= csub_n; dvt <= dvt_n; end
  always_ff @(posedge clk)
    if (rst || fe_redir.valid) dqv <= '0;
    else if (dec_go) begin dqv <= cuv; dq <= cu; end

  // ------------------------------------------------------------------ rename state
  preg_t          rat [NAR], amt [NAR];
  preg_t          ck_rat [NCK][NAR];
  logic [PRL:0]   ck_fl [NCK];
  lqid_t          ck_lq [NCK];
  sqid_t          ck_sq [NCK];
  ckid_t          ck_head, ck_tail;
  preg_t          fl [NPR];                // free list ring; recovery just moves the head back
  logic [PRL:0]   fl_head, fl_tail, fl_chead;
  logic [2*NPR-1:0] prdy;                  // upper half: vector registers
  localparam int NFL = NPR - 65, NVF = NVPR - 32;           // free at reset
  logic [VPL-1:0] vfl [NVPR];
  logic [VPL:0]   vfl_head, vfl_tail, vfl_chead, vflh_n, vflh_k [DW], ck_vfl [NCK];
  function automatic preg_t map0(input int r); return r >= AVL ? preg_t'(64) : r >= 64 ? preg_t'(NPR + r - 64) : preg_t'(r); endfunction
  lqid_t          lq_tail, lq_head;
  sqid_t          sq_tail, sq_head, sq_cp;

  // reorder buffer
  uop_t           rb [NROB];
  logic           rdone_a [NROB], rdone_b [NROB], rexc [NROB], rreplay [NROB], rbnc [NROB], rmisp [NROB], rtaken [NROB];
  logic [4:0]     rcause [NROB];
  logic [4:0]     rff [NROB];               // floating-point flags
  xlen_t          rtval [NROB], rtgt [NROB];
  robid_t         rob_head, rob_tail;
  wire robid_t    rob_n = rob_tail - rob_head;

  logic           iqi_rdy, iqm_rdy, iqs_rdy, iqf_rdy, iqv_rdy;
  // the serial unit changes registers in place, so later vector instructions wait at rename until it is done
  logic           sv_v, vecw;
  robid_t         sv_rob;
  always_comb begin vecw = 0; for (int i = 0; i < DW; i++) if (dqv[i] && (dq[i].isv || isser(dq[i]))) vecw = 1; end
  function automatic logic isys(input uop_t u); return u.fu == FU_SYS; endfunction
  function automatic logic isser(input uop_t u); return u.fu == FU_SYS && sysop_t'(u.op[4:0]) == S_VEC; endfunction
  assign ren_go = |dqv && !cf && !(sv_v && vecw) && iqv_rdy && (VPL+1)'(vfl_tail - vfl_head) >= (VPL+1)'(DW) && !kill.valid && !brd.valid && rob_n <= robid_t'(NROB - DW)
                  && (PRL+1)'(fl_tail - fl_head) >= (PRL+1)'(DW) && lqid_t'(lq_tail - lq_head) <= lqid_t'(NLQ - DW)
                  && sqid_t'(sq_tail - sq_head) <= sqid_t'(NSQ - DW) && ckid_t'(ck_tail - ck_head) <= ckid_t'(NCK - DW)
                  && iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy;

  function automatic logic isvr(input areg_t r); return r[6:5] == 2'b10; endfunction
  // Loads do the add before them: if the base comes from an add, addi or sh[123]add of the same group, the load takes that
  // instruction's operands and does not wait for it.  The add still executes.  When it overwrites its own operand, the load
  // holds the old register in the same way as a move does.
  // Move elimination: the new name shares the old one's register.  sh_* lists the registers that may have several names; one of
  // those is not freed when a name is overwritten but marked, and a scan of the committed map then decides.  sm_* are the
  // eliminated moves in flight, which that map does not show yet.
  localparam int SHL = $clog2(NSH);
  logic [NSH-1:0]     sh_v, sh_pend, sh_nv, sh_ref, sh_use;
  preg_t              sh_p [NSH], sh_np [NSH];
  logic [SHL-1:0]     sm_s [1 << NMVL], sm_ns [2];
  logic [NMVL:0]      sm_head, sm_tail, smt_n, smt_k [DW], ck_sm [NCK];
  uop_t [DW-1:0]  ru;
  preg_t          rat_n [NAR];
  preg_t          rat_k [DW][NAR];          // map after each instruction of the group
  logic [PRL:0]   flh_n, flh_k [DW];
  lqid_t          lqt_n, lqt_k [DW];
  sqid_t          sqt_n, sqt_k [DW];
  ckid_t          ckt_n;
  always_comb begin
    rat_n = rat; flh_n = fl_head; lqt_n = lq_tail; sqt_n = sq_tail; ckt_n = ck_tail; vflh_n = vfl_head;
    smt_n = sm_tail; sh_nv = sh_v; sh_np = sh_p; sh_use = '0; sm_ns = '{default: '0};
    for (int i = 0; i < DW; i++) begin
      ru[i] = dq[i];
      ru[i].rob = rob_tail + robid_t'(i);
      ru[i].ps1 = rat_n[dq[i].rs1]; ru[i].ps2 = rat_n[dq[i].rs2]; ru[i].ps3 = rat_n[dq[i].rs3];
      ru[i].ps4 = rat_n[dq[i].rs4]; ru[i].ps5 = rat_n[dq[i].rs5];
      ru[i].lq = lqt_n; ru[i].sq = sqt_n; ru[i].ck = ckt_n;
      ru[i].pd = '0; ru[i].pold = '0;
      ru[i].mv = 0; ru[i].smr = 0; ru[i].ash = 0;
      if (dqv[i] && dq[i].fu == FU_LD && !dq[i].isv) begin
        int j; logic h1, h5, hit, got; logic [SHL-1:0] s; preg_t p;
        j = -1; hit = 0; got = 0; s = '0;
        for (int k = 0; k < i; k++) if (dqv[k] && dq[k].rdv && dq[k].rd == dq[i].rs1) j = k;
        if (j >= 0 && dq[j].fu == FU_ALU && !ru[j].mv && !dq[j].w && !dq[j].usepc
            && (dq[j].useimm ? dq[j].op == 6'(A_ADD) && !dq[j].uw && (&dq[j].imm[31:11] || !(|dq[j].imm[31:11]))
                             : dq[j].op inside {6'(A_ADD), 6'(A_SH1ADD), 6'(A_SH2ADD), 6'(A_SH3ADD)})) begin
          h1 = rat_n[dq[j].rs1] != ru[j].ps1;                          // operands that have lost their name since
          h5 = !dq[j].useimm && rat_n[dq[j].rs2] != ru[j].ps2;
          p = h1 ? ru[j].ps1 : ru[j].ps2;
          for (int k = 0; k < NSH; k++) if (!sh_nv[k]) begin got = 1; s = SHL'(k); end
          for (int k = 0; k < NSH; k++) if (sh_nv[k] && sh_np[k] == p) begin hit = 1; s = SHL'(k); end
          if (!(h1 && h5 && ru[j].ps1 != ru[j].ps2) && (!(h1 || h5) || ((hit || got) && (NMVL+1)'(smt_n - sm_tail) < 2 && (NMVL+1)'(smt_n - sm_head) < (NMVL+1)'(1 << NMVL)))) begin
            if (dq[j].useimm) begin ru[i].ps1 = ru[j].ps1; ru[i].imm = dq[i].imm + dq[j].imm; end
            else begin
              ru[i].ps1 = ru[j].ps2; ru[i].ps5 = ru[j].ps1; ru[i].uw = dq[j].uw;
              ru[i].ash = dq[j].op == 6'(A_SH1ADD) ? 2'd1 : dq[j].op == 6'(A_SH2ADD) ? 2'd2 : dq[j].op == 6'(A_SH3ADD) ? 2'd3 : 2'd0;
            end
            if (h1 || h5) begin
              ru[i].smr = 1; sh_nv[s] = 1; sh_np[s] = p; sh_use[s] = 1; sm_ns[1'(smt_n - sm_tail)] = s; smt_n = smt_n + 1;
            end
          end
        end
      end
      if (dqv[i]) begin
        if (dq[i].mv) begin
          preg_t p; logic hit, got; logic [SHL-1:0] s;
          p = rat_n[dq[i].rs1]; hit = 0; got = 0; s = '0;
          for (int k = 0; k < NSH; k++) if (!sh_nv[k]) begin got = 1; s = SHL'(k); end
          for (int k = 0; k < NSH; k++) if (sh_nv[k] && sh_np[k] == p) begin hit = 1; s = SHL'(k); end
          if (p == 0) ru[i].mv = 1;                              // zero needs no register at all
          else if ((hit || got) && (NMVL+1)'(smt_n - sm_tail) < 2 && (NMVL+1)'(smt_n - sm_head) < (NMVL+1)'(1 << NMVL)) begin
            ru[i].mv = 1; ru[i].smr = 1; sh_nv[s] = 1; sh_np[s] = p; sh_use[s] = 1;
            sm_ns[1'(smt_n - sm_tail)] = s; smt_n = smt_n + 1;
          end
          if (ru[i].mv) begin ru[i].fu = FU_NONE; ru[i].pold = rat_n[dq[i].rd]; ru[i].pd = p; rat_n[dq[i].rd] = p; end
        end
        if (dq[i].rdv && !ru[i].mv) begin
          ru[i].pold = rat_n[dq[i].rd];
          if (isvr(dq[i].rd)) begin ru[i].pd = {1'b1, PRL'(vfl[vflh_n[VPL-1:0]])}; vflh_n = vflh_n + 1; end
          else begin ru[i].pd = fl[flh_n[PRL-1:0]]; flh_n = flh_n + 1; end
          rat_n[dq[i].rd] = ru[i].pd;
        end
        if (dq[i].fu == FU_LD) lqt_n = lqt_n + 1;
        if (dq[i].fu == FU_ST) sqt_n = sqt_n + 1;
        if (dq[i].fu == FU_BR) ckt_n = ckt_n + 1;
      end
      rat_k[i] = rat_n; flh_k[i] = flh_n; vflh_k[i] = vflh_n; smt_k[i] = smt_n; lqt_k[i] = lqt_n; sqt_k[i] = sqt_n;
    end
  end

  // ------------------------------------------------------------------ wakeup and issue
  localparam int NI = 5;                   // ALU0/BR ALU1/BR ALU2 ALU3/MUL DIV
  localparam int NWX = NALU + 1 + 1 + (NLD + 1) + NFP + 1 + 1;
  localparam int NWS = NWX + NVX;          // ports that can wake scalar registers come first
  localparam int NW = NWS + NVX + NLD + 1 + 1;
  logic  [NW-1:0]       wk_v;
  logic  [NLD-1:0]      sp_v, sp_bad;
  preg_t [NLD-1:0]      sp_p, sp_bp;
  preg_t [NW-1:0]       wk_p;
  logic  [DW-1:0]       ev_i, ev_m, ev_s, ev_f, ev_v;
  logic  [DW-1:0][NSRC-1:0] er, em, es;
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
        // a register allocated earlier in this group cannot be ready
        for (int j = 0; j < i; j++) if (dqv[j] && ru[j].rdv && !ru[j].mv && ru[j].pd == rs_t[i][k]) er[i][k] = 0;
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
      em[i] = er[i]; em[i][1] = 1; es[i] = '1; es[i][0] = er[i][1];
      ev_v[i] = ren_go && dqv[i] && ru[i].fu == FU_V;
      ep_v[i] = ru[i].op == 6'(VO_ALU) ? 2'b11 : ru[i].op == 6'(VO_FRED) ? 2'b01 : ru[i].op == 6'(VO_FP) ? 2'((1 << NVFP) - 1) : 2'b10;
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
  iq_split #(.N(QINT), .NP(NI), .NW(NWS)) iqi(.clk, .rst, .want(wt_i), .flush_all(cf), .kill, .enq_v(ev_i), .enq(ru), .enq_r(er),
    .enq_ports(ep_i), .ready(iqi_rdy), .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok({div_ok, 4'b1111}), .iss_v(is_v), .iss(is_u));
  iq_split #(.N(QMEM), .NP(NLD+1), .NW(NW), .NS(5)) iqm(.clk, .rst, .want(wt_m), .flush_all(cf), .kill, .enq_v(ev_m), .enq(um), .enq_r(em),
    .enq_ports(ep_m), .ready(iqm_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok(~ld_block), .iss_v(ms_v), .iss(ms_u));
  iq #(.N(QSTD), .NP(NSTD), .NW(NW), .NS(1)) iqs(.clk, .rst, .flush_all(cf), .kill, .enq_v(ev_s), .enq(us), .enq_r(es),
    .enq_ports(ep_s), .ready(iqs_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1), .iss_v(ss_v), .iss(ss_u));

  logic [NFP:0]     fs_v;  uop_t [NFP:0]    fs_u;
  logic             fdiv_ok;
  iq #(.N(QFP), .NP(NFP+1), .NW(NWS)) iqf(.clk, .rst, .flush_all(cf), .kill, .enq_v(ev_f), .enq(ru), .enq_r(er),
    .enq_ports(ep_f), .ready(iqf_rdy), .wk_v(wk_v[NWS-1:0]), .wk_p(wk_p[NWS-1:0]), .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok({fdiv_ok, 2'b11}), .iss_v(fs_v), .iss(fs_u));

  logic [NVX-1:0]   gs_v;  uop_t [NVX-1:0]  gs_u;
  logic             isfr;                    // pipe 0 reads the operands of a floating-point reduction
  logic [2:0]       fr_n;
  iq #(.N(QV), .NP(NVX), .NW(NW), .NS(5)) iqv(.clk, .rst, .flush_all(cf), .kill, .enq_v(ev_v), .enq(ru), .enq_r(er),
    .enq_ports(ep_v), .ready(iqv_rdy), .wk_v, .wk_p, .sp_v, .sp_p, .sp_bad, .sp_bp, .port_ok('1), .hold(3'(isfr) + fr_n >= 3'd4), .iss_v(gs_v), .iss(gs_u));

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
  function automatic logic vlong(input uop_t u); return u.op[2:0] > 3'(VO_PRM); endfunction      // takes four cycles
  logic [NALU-1:0] ex_alu;                 // ALU or branch result this cycle
  always_comb for (int p = 0; p < NALU; p++) ex_alu[p] = ex_v[p] && ex[p].fu inside {FU_ALU, FU_BR};

  localparam int FRP = 2*NI + (NLD+1) + NSTD;         // first floating-point read port
  localparam int VRP = FRP + 3*(NFP+1);               // vector pipes: scalar operand and vl; memory operations: vl
  localparam int NRP = VRP + 2*NVX + NLD + 1;
  preg_t [NRP-1:0] rp;
  xlen_t [NRP-1:0] rv;
  always_comb begin
    for (int p = 0; p < NI; p++) begin rp[2*p] = rr[p].ps1; rp[2*p+1] = rr[p].ps2; end
    for (int p = 0; p <= NLD; p++) rp[2*NI+p] = rm[p].ps1;
    for (int p = 0; p < NSTD; p++) rp[2*NI+NLD+1+p] = rs[p].ps1;
    for (int p = 0; p <= NFP; p++) begin rp[FRP+3*p] = rf[p].ps1; rp[FRP+3*p+1] = rf[p].ps2; rp[FRP+3*p+2] = rf[p].ps3; end
    for (int p = 0; p < NVX; p++) begin rp[VRP+2*p] = g[p][0].ps1; rp[VRP+2*p+1] = g[p][0].ps5; end
    for (int p = 0; p <= NLD; p++) rp[VRP+2*NVX+p] = rm[p].ps5;
    for (int r = 0; r < NRP; r++) begin
      rv[r] = prf[rp[r][PRL-1:0]];
      for (int p = 0; p < NALU; p++) if (ex_alu[p] && ex[p].rdv && ex[p].pd == rp[r]) rv[r] = ex_y[p];
      if (m3_v && m3.rdv && m3.pd == rp[r]) rv[r] = m3_y;
      for (int p = 0; p < NFP; p++) if (f4_v[p] && f4[p].rdv && f4[p].pd == rp[r]) rv[r] = f4_y[p];
      for (int p = 0; p < NVX; p++) if (g_v[p][2] && g[p][2].rdv && !vlong(g[p][2]) && g[p][2].pd == rp[r]) rv[r] = vxo[p];
      if (rp[r] == '0) rv[r] = '0;
    end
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
  for (genvar p = 0; p < NVX; p++) begin : vps
    vpipe #(.FP(p < NVFP), .MX(p == NVX-1)) vp(.clk, .rst, .frm, .v(g_v[p][0]), .u(g[p][0]), .s1(vrv[4*p]), .s2(vrv[4*p+1]), .od(vrv[4*p+2]), .v0(vrv[4*p+3]),
      .x(rv[VRP+2*p]), .vl(rv[VRP+2*p+1][7:0]), .bnc(vbnc[p]), .y2(vy2[p]), .xo(vxo[p]), .y4(vy4[p]), .fl4(vfl4[p]));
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
        mf[p][b] = e >= rv[VRP+2*NVX+p][7:0] ? rm[p].vta : rm[p].vma;
        if (mb[p][b]) mz[p] = b > 7 ? 3'd4 : b > 3 ? 3'd3 : b > 1 ? 3'd2 : 3'(b);
      end
      mbad[p] = !whole && rm[p].vnold && rv[VRP+2*NVX+p][7:0] == 0;       // nothing may be written, and the old value was not kept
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
  mulpipe mul(.clk, .op(ex[3].op[4:0]), .w(ex[3].w), .a(ex_a[3]), .b(ex_b[3]), .y(m3_y));
  wire ex_mul = ex_v[3] && ex[3].fu == FU_MUL;
  always_ff @(posedge clk) begin
    m2_v <= ex_mul && !dead(ex[3].rob) && !rst; m2 <= ex[3];
    m3_v <= m2_v && !dead(m2.rob) && !rst;      m3 <= m2;
  end
  uop_t  divu; xlen_t div_y; logic div_busy, div_done, div_kill;
  assign div_kill = cf || (kill.valid && younger(divu.rob, kill.rob));
  assign div_ok = !div_busy && !rr_v[4] && !ex_v[4];
  divider div(.clk, .rst, .start(ex_v[4] && !dead(ex[4].rob)), .kill(div_kill && div_busy), .op(ex[4].op[4:0]), .w(ex[4].w),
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
  logic  [NLD:0] lw_v;                                  // vector load about to deliver its data
  logic  [NLD:0] wb_v, wb_rdv, lx_v, lx_pf;  preg_t [NLD:0] wb_p;  xlen_t [NLD:0] wb_d, lx_tval;  robid_t [NLD:0] wb_rob, lx_rob;
  logic          sta_v;  robid_t sta_rob;
  logic  [1:0]   viol_v; robid_t [1:0] viol_rob;
  logic  [3:0]   cm_ld, cm_st;
  logic          ns_v, ns_done, ns_exc, clean_v, clean_done, sq_idle, io_busy;
  logic  [3:0]   ns_cause;
  xlen_t         sa, sb, ns_rd;
  logic  [7:0]   svl;                                   // vl for the instruction at the head
  logic  [NLD:0] mbn_v;  robid_t [NLD:0] mbn_rob;       // vector memory operations that need the serial unit
  logic  [CW-1:0][SQL-1:0] cs_i;
  uop_t          hu;                                    // instruction at the head
  wire sysop_t   hop = sysop_t'(hu.op[4:0]);
  logic          vm_v, vm_we, vm_chk;  logic [1:0] vm_size;  xlen_t vm_a, vm_wd;     // vector element access
  sqid_t [NSTD-1:0] sd_sq;  vreg_t [NSTD-1:0] sd_d;  logic [NSTD-1:0] sd_v;
  logic [DW-1:0] al_v;
  always_comb begin
    for (int p = 0; p < NSTD; p++) begin sd_v[p] = rs_v[p] && !dead(rs[p].rob); sd_sq[p] = rs[p].sq; sd_d[p] = rs[p].ps1[PRL] ? vrv[4*NVX+2*(NLD+1)+p] : 128'(rv[2*NI+NLD+1+p]); end
    al_v = dqv;
  end
  lsu lsu(.clk, .rst, .nopf, .cf, .kill, .rob_head, .al_go(ren_go), .al_v, .al(ru), .lw_v, .sq_tail,
    .rl_v(rm_v[NLD-1:0]), .rl(rm[NLD-1:0]), .rl_a(rv[2*NI +: NLD]), .rl_x(rv[VRP+2*NVX +: NLD]), .rs_v(rm_v[NLD]), .rs(rm[NLD]), .rs_a(rv[2*NI+NLD]),
    .rl_bm(mb), .rl_fm(mf), .rl_sz(mz), .rl_bad(mbad), .vl_v, .vl_p, .vl_o, .vl_d, .vl_bm, .vl_fm, .mbn_v, .mbn_rob,
    .cs_i, .cs_a(tr_vsl), .cs_l(tr_vsp), .cs_d(tr_vsq), .cs_m(tr_vsm),
    .sd_v, .sd_sq, .sd_d, .ld_block, .wb_v, .wb_rdv, .wb_p, .wb_d, .sp_v, .sp_p, .sp_bad, .sp_bp, .wb_rob, .sta_v, .sta_rob, .lx_v, .lx_rob, .lx_tval, .lx_pf, .ctx(dctx), .pmpcfg, .pmpaddr, .tlb_flush,
    .tlb_fill(dw_fill), .wks_v(dw_busy), .wks_ns(dw_bns), .wks_vpn(dw_vpn), .walk_id(dw_id), .tlb_e, .walk_v(dw_v), .walk_va(dw_va), .walk_ns(dw_ns), .ns_ctx, .ns_hv(y_hv), .ns_hx(y_hx), .ns_mis(hl_mis), .pw_v, .pw_we, .pw_pa, .pw_wd, .pw_ack, .pw_d, .ns_cbo(hu.instr[22:20]), .l2_fl(d_fl), .l2_inv(d_inv), .l2_fdone(d_fdone),
    .viol_v, .viol_rob, .cm_ld, .cm_st, .lq_head, .sq_head, .sq_cp, .ns_v, .ns_op(hop == S_VEC ? (vm_we ? S_VST : S_VLD) : hop == S_HLV ? S_VLD : hop == S_HSV ? S_VST : hop), .ns_chk(hop == S_VEC ? vm_chk : hl_chk), .ns_f5(hop == S_VEC || y_hv ? 5'b11111 : hu.instr[31:27]),
    .ns_size(hop == S_VEC ? vm_size : hl_mis ? 2'd0 : hu.msize), .ns_addr(ns_a), .ns_wd(hop == S_VEC ? vm_wd : y_hv ? sb >> {hl_k, 3'b0} : sb), .ns_done, .ns_exc, .ns_cause, .ns_rd, .clean_v, .clean_done, .sq_idle, .io_busy,
    .io_v, .io_we, .io_addr, .io_wd, .io_size, .io_ack, .io_rd, .l2_v(d_v), .l2_we(d_we), .l2_line(d_line), .l2_wd(d_wd),
    .l2_id(d_id), .l2_rdy(d_rdy), .f_v(dr_v), .f_id(dr_id), .f_d(dr_d), .f_rdy(dr_rdy), .ev_dmiss(ev[2]), .ev_pf(ev[3]), .ev_fwd(ev[4]),
    .vs_v(tr_vst), .vs_a(tr_vsa), .vs_d(tr_vsd), .vs_s(tr_vss), .dr_v(st_v), .dr_addr(st_addr), .dr_data(st_data), .dr_size(st_size));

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
    else if (rw_v && rw_done && rw_ok) tlb_flush = '{1'b1, 1'b1, rtval[hi][58:12], 1'b0, 16'b0};      // what the TLBs hold is out of date
    else if (yst == Y_EX && hop == S_SFENCE && y_fin && !y_exc && hu.instr[31:25] != 7'h0c)
      tlb_flush = '{1'b1, hu.instr[19:15] != 0, sa[58:12], hu.instr[24:20] != 0, sb[15:0]};
    // entries are found by guest virtual address, so a fence on guest physical ones clears everything
    else if (yst == Y_EX && hop == S_HFENCE && y_fin && !y_exc) tlb_flush = hu.instr[30] ? '{1'b1, 1'b0, 47'b0, 1'b0, 16'b0}
                                                                            : '{1'b1, hu.instr[19:15] != 0, sa[58:12], hu.instr[24:20] != 0, sb[15:0]};
  end
  wire         head_v = rob_n != 0;
  wire [ROBL-1:0] hi = rob_head[ROBL-1:0];
  assign hu = rb[hi];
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
    .vxsat, .m_v(vm_v), .m_we(vm_we), .m_chk(vm_chk), .m_size(vm_size), .m_a(vm_a), .m_wd(vm_wd), .m_done(ns_done), .m_exc(ns_exc), .m_cause(ns_cause), .m_rd(ns_rd));
  assign clean_v = yst == Y_EX && hop == S_FENCEI && sq_idle;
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
      S_FENCEI: y_fin = clean_done;
      S_VEC:    begin y_fin = v_fin; y_exc = v_exc; y_cause = 5'(v_cause); y_d = v_rd; end
      S_CBO:    begin y_fin = cbo_ill || ns_done; y_exc = cbo_ill || ns_exc; y_cause = cbo_ill ? icause(cbo_vir) : 5'(ns_cause); end
      default:  begin y_fin = ns_done; y_exc = ns_exc; y_cause = 5'(ns_cause); y_d = ns_rd; end
    endcase
    y_wr = y_fin && !y_exc && hu.rdv;
  end
  xlen_t yret;
  always_ff @(posedge clk) begin
    ic_inval <= yst == Y_EX && hop == S_FENCEI && clean_done && !rst;
    if (rst || cf) yst <= Y_IDLE;
    else case (yst)
      Y_IDLE: if (head_v && hu.fu == FU_SYS && !rdone_a[hi] && !irq_take && !trap) begin
                yst <= Y_EX; sa <= hu.ps1 == 0 ? '0 : prf[hu.ps1[PRL-1:0]]; sb <= hu.ps2 == 0 ? '0 : prf[hu.ps2[PRL-1:0]]; svl <= prf[amt[AVL][PRL-1:0]][7:0];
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
  csr csr(.clk, .rst, .dot_en, .acc(yst == Y_EX && y_csr && y_csrgo), .addr(hu.instr[31:20]), .op(hop == S_CSRRW ? 2'd0 : hop == S_CSRRS ? 2'd1 : 2'd2),
    .wen(y_wen), .wdata(hu.instr[14] ? 64'(hu.instr[19:15]) : sa), .rdata(csr_rd), .illegal(csr_ill), .virtual_(csr_vir),
    .trap, .trap_int, .trap_cause(trap_int ? 5'(irq_cause) : rcause[hi]), .trap_pc(hu.pc), .trap_val(trap_int ? '0 : rtval[hi]), .trap_vec,
    .trap_val2(gpf ? fgpa >> 2 : '0), .trap_inst(gpf && fimp != 0 ? (fimp == 2'd1 ? 64'h3000 : 64'h3020) : '0), .trap_gva(!trap_int && fgva),
    .mret(yst == Y_EX && hop == S_MRET && !mret_ill), .sret(yst == Y_EX && hop == S_SRET && !sret_ill), .ret_pc,
    .mret_ill, .sret_ill, .wfi_ill, .sfence_ill, .cbi_ill, .cbc_ill, .cbz_ill, .sinval_ill, .hfence_ill, .gfence_ill, .hlv_ill,
    .sret_vir, .wfi_vir, .sfence_vir, .sinval_vir, .cbi_vir, .cbc_vir, .cbz_vir, .hctx, .vsatp, .hgatp, .virt, .hev, .ninstr(cinstr), .fp_fl, .fp_dirty, .fs, .frm, .vs, .v_dirty(v_dirty || cvdirty), .vcw, .vcd, .vl(64'(svl)), .vtype, .vstart, .vxrm, .vxsat, .ictx, .dctx, .satp, .pmpcfg, .pmpaddr, .satp_wr, .satp_mch, .prv, .mtip, .msip, .meip, .seip, .mtime, .irq, .irq_cause);

  // ------------------------------------------------------------------ commit
  assign irq_take = irq && head_v && hu.first && !cf && !rdone_a[hi] && yst == Y_IDLE && !io_busy && !io_v;
  logic [3:0]     nc, nbr, ncl;
  // fences, instruction and data cache misses, branch recoveries, ordering replays, branches, loads, stores, instruction and data TLB fills
  assign hev = {4'(dw_fill), 4'(iw_fill), cm_st, cm_ld, nbr, 4'(ev[6]), 4'(ev[5]), 4'(ev[2]), 4'(ev[0]), 4'(yst == Y_EX && hop == S_FENCE && y_fin)};
  logic [CW-1:0]  cv;
  logic           cflush, pfreal;                 // the fault at the head has been confirmed
  always_ff @(posedge clk) if (rst || trap || cf) pfreal <= 0; else if (rw_v && rw_done && !rw_ok) pfreal <= 1;
  // about the fault at the head: guest page fault; its address is a guest virtual one
  wire            gpf  = rcause[hi] inside {5'd20, 5'd21, 5'd23};
  wire            fgva = rcause[hi] inside {5'd0, 5'd1, 5'd3, 5'd12, 5'd20} ? virt
                         : rcause[hi] inside {5'd4, 5'd5, 5'd6, 5'd7, 5'd13, 5'd15, 5'd21, 5'd23} && (y_hv || dctx.v);
  assign rw_ctx = rcause[hi] == 5'd12 ? ictx : ns_ctx;
  always_ff @(posedge clk) if (rw_v && rw_done) begin fgpa <= rw_gpa; fimp <= rw_imp; end
  assign rw_acc = y_hx ? 2'd3 : rcause[hi] == 5'd12 ? 2'd2 : rcause[hi] == 5'd13 || (isys(hu) && hop == S_CBO && !hu.instr[22]) ? 2'd0 : 2'd1;
  xlen_t          cflush_pc;
  always_comb begin
    logic stop; logic [2:0] ncf;
    cv = '0; nc = 0; cm_ld = 0; cm_st = 0; nbr = 0; ncf = 0; trap = 0; trap_int = 0; cflush = 0; rw_v = 0; cflush_pc = '0; train = '0;
    stop = cf; fp_fl = '0; fp_dirty = 0; ncl = 0; vtw = 0; vtd = '0; cvdirty = 0; tr_vs = '0; cs_i = '0;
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
            // a page fault is confirmed by a walk made after older stores have reached the cache: one of them may just have
            // made the page valid
            if (rcause[x] inside {5'd12, 5'd13, 5'd15} && !pfreal) begin
              rw_v = sq_idle; cflush = rw_v && rw_done && rw_ok; cflush_pc = c.pc;
            end else begin trap = 1; cflush = 1; cflush_pc = trap_vec; end
          end
        end
        else if (rbnc[x] || rreplay[x]) begin stop = 1; if (i == 0) begin cflush = 1; cflush_pc = c.pc; end end
        else if ((c.fu == FU_BR || c.bt != BT_COND) && ncf == 2) stop = 1;
        else begin
          cv[i] = 1; nc = nc + 1; if (c.last) ncl = ncl + 1;
          fp_fl |= rff[x]; fp_dirty |= (c.rdv && c.rd[6:5] == 2'b01) || |rff[x];
          if (c.vset) begin vtw = 1; vtd = c.vt; end
          if (c.isv && c.fu != FU_ST) cvdirty = 1;
          if (c.isv && c.fu == FU_ST) begin tr_vs[i] = 1; cs_i[i] = c.sq[SQL-1:0]; end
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
            if ((sysop_t'(c.op[4:0]) inside {S_CSRRW, S_CSRRS, S_CSRRC} && (sysop_t'(c.op[4:0]) == S_CSRRW || c.instr[19:15] != 0))
                || sysop_t'(c.op[4:0]) inside {S_FENCEI, S_SFENCE, S_HFENCE} || (isys(c) && sysop_t'(c.op[4:0]) == S_CBO && !c.instr[22]) || (isser(c) && c.instr[6:0] == 7'h57 && c.instr[14:12] == 3'd7)) begin cflush = 1; cflush_pc = c.pc + 64'd4; end
            if (sysop_t'(c.op[4:0]) inside {S_MRET, S_SRET}) begin cflush = 1; cflush_pc = yret; end
          end
          tr_v[i] = c.last; tr_rdv[i] = c.rdv && c.rd < 7'd64; tr_pc[i] = c.pc; tr_instr[i] = c.instr; tr_rd[i] = c.rd[5:0]; tr_wd[i] = prf[c.pd[PRL-1:0]];
          tr_sync[i] = c.fu == FU_SYS;
        end
      end else stop = 1;
    end
    cinstr = ncl;
  end
  assign tr_trap = trap; assign tr_int = trap_int; assign tr_cause = trap_int ? 5'(irq_cause) : rcause[hi]; assign tr_tval = rtval[hi];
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
  // a shared register none of whose names is in flight: free if the committed map no longer names it, ordinary again if it does once
  logic [SHL-1:0] shc, sh_scan;
  logic           shc_go, shc_one, shc_many;
  always_comb begin
    sh_ref = '0;
    for (int k = 0; k < (1 << NMVL); k++) if (NMVL'(NMVL'(k) - sm_head[NMVL-1:0]) < (NMVL+1)'(sm_tail - sm_head)) sh_ref[sm_s[k]] = 1;
    shc = sh_scan;
    for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_pend[k] && !sh_ref[k]) shc = SHL'(k);
    shc_go = sh_v[shc] && !sh_ref[shc] && !(ren_go && sh_use[shc]);
    for (int i = 0; i < CW; i++) if (cv[i] && rb[ROBL'(rob_head + robid_t'(i))].rdv && rb[ROBL'(rob_head + robid_t'(i))].pold == sh_p[shc]) shc_go = 0;
    shc_one = 0; shc_many = 0;
    for (int r = 0; r < 64; r++) if (amt[r] == sh_p[shc]) begin shc_many |= shc_one; shc_one = 1; end
  end

  always_comb begin
    wk_v = '0; wk_p = '0;
    for (int p = 0; p < NALU; p++) begin wk_v[p] = is_v[p] && is_u[p].rdv && is_u[p].fu != FU_MUL; wk_p[p] = is_u[p].pd; end
    wk_v[NALU] = ex_mul && ex[3].rdv;                wk_p[NALU] = ex[3].pd;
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
      for (int i = 0; i < NAR; i++) begin rat[i] <= map0(i); amt[i] <= map0(i); end
      for (int i = 0; i < NPR; i++) begin fl[i] <= preg_t'((i + 65) % NPR); prf[i] <= '0; end
      for (int i = 0; i < NVPR; i++) vfl[i] <= VPL'(i + 32);
      vfl_head <= 0; vfl_chead <= 0; vfl_tail <= (VPL+1)'(NVF); sv_v <= 0; vser <= 0;
      sh_v <= '0; sh_pend <= '0; sm_head <= 0; sm_tail <= 0; sh_scan <= 0;
      fl_head <= 0; fl_chead <= 0; fl_tail <= (PRL+1)'(NFL); prdy <= '1;
      ck_head <= 0; ck_tail <= 0; lq_tail <= 0; sq_tail <= 0; rob_head <= 0; rob_tail <= 0; ftq_head <= 0;
    end else begin
      logic [PRL:0] ft, fc; logic [VPL:0] vft, vfc; logic [NMVL:0] smh;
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
          rcause[lx_rob[p][ROBL-1:0]] <= p == NLD ? (lx_pf[p] ? 5'd15 : 5'd7) : (lx_pf[p] ? 5'd13 : 5'd5);
        end
      end
      for (int p = 0; p < NVX; p++) begin
        if (vbnc[p] && !dead(g[p][1].rob)) rbnc[g[p][1].rob[ROBL-1:0]] <= 1;
        if (g_v[p][2] && !vlong(g[p][2]) && !dead(g[p][2].rob)) begin
          rdone_a[g[p][2].rob[ROBL-1:0]] <= 1;
          if (g[p][2].rdv && !g[p][2].pd[PRL]) prf[g[p][2].pd[PRL-1:0]] <= vxo[p];
        end
        if (g_v[p][4] && vlong(g[p][4]) && !dead(g[p][4].rob)) begin rdone_a[g[p][4].rob[ROBL-1:0]] <= 1; rff[g[p][4].rob[ROBL-1:0]] <= vfl4[p]; end
      end
      if (fr_done) begin rdone_a[fr_u.rob[ROBL-1:0]] <= 1; rff[fr_u.rob[ROBL-1:0]] <= fr_fl; end
      for (int p = 0; p <= NLD; p++) if (mbn_v[p]) begin rdone_a[mbn_rob[p][ROBL-1:0]] <= 1; rbnc[mbn_rob[p][ROBL-1:0]] <= 1; end
      if (v_vlw) prf[amt[AVL][PRL-1:0]] <= v_vld;
      if (sta_v) rdone_a[sta_rob[ROBL-1:0]] <= 1;
      for (int p = 0; p < NSTD; p++) if (sd_v[p]) rdone_b[rs[p].rob[ROBL-1:0]] <= 1;
      for (int p = 0; p < 2; p++) if (viol_v[p]) rreplay[viol_rob[p][ROBL-1:0]] <= 1;
      if (y_fin) begin
        rdone_a[hi] <= 1; rexc[hi] <= y_exc; rcause[hi] <= y_cause;
        if (hop == S_VEC && !y_exc) rff[hi] <= v_ffl;
        rtval[hi] <= y_mem ? ns_a : y_hv && !hlv_ill ? (y_exc ? ns_a : '0) : (hop == S_VEC && v_mexc) ? pm(v_tval, dctx) : y_exc ? 64'(hu.instr) : '0;
        if (y_wr) prf[hu.pd] <= y_d;
      end
      if (rw_v && rw_done && rw_res == 2'd2) rcause[hi] <= rcause[hi] == 5'd12 ? 5'd1 : rcause[hi] == 5'd13 ? 5'd5 : 5'd7;
      if (rw_v && rw_done && rw_res == 2'd3) rcause[hi] <= rcause[hi] + 5'd8;
      for (int w = 0; w < NW; w++) if (wk_v[w]) prdy[wk_p[w]] <= 1;

      // rename and dispatch
      if (ren_go) begin
        logic [2:0] n;
        n = 0;
        rat <= rat_n; fl_head <= flh_n; vfl_head <= vflh_n; lq_tail <= lqt_n; sq_tail <= sqt_n; ck_tail <= ckt_n;
        for (int i = 0; i < DW; i++) if (dqv[i]) begin
          logic [ROBL-1:0] x;
          x = ru[i].rob[ROBL-1:0]; n = n + 1;
          rb[x] <= ru[i];
          rdone_a[x] <= ru[i].fu == FU_NONE; rdone_b[x] <= ru[i].fu != FU_ST;
          rexc[x] <= ru[i].exc; rcause[x] <= ru[i].cause; rreplay[x] <= 0; rbnc[x] <= 0; rmisp[x] <= 0; rff[x] <= 0;
          rtval[x] <= ru[i].cause == 5'd2 ? 64'(ru[i].imm) : ru[i].cause inside {5'd1, 5'd12} ? ru[i].pc + 64'(ru[i].imm) : ru[i].cause == 5'd3 ? ru[i].pc : '0;
          if (ru[i].rdv && !ru[i].mv) prdy[ru[i].pd] <= 0;
          if (ru[i].fu == FU_BR) begin
            ck_rat[ru[i].ck[CKL-1:0]] <= rat_k[i]; ck_fl[ru[i].ck[CKL-1:0]] <= flh_k[i]; ck_vfl[ru[i].ck[CKL-1:0]] <= vflh_k[i]; ck_sm[ru[i].ck[CKL-1:0]] <= smt_k[i]; ck_vt[ru[i].ck[CKL-1:0]] <= {ru[i].vill, ru[i].vt};
            ck_lq[ru[i].ck[CKL-1:0]] <= lqt_k[i]; ck_sq[ru[i].ck[CKL-1:0]] <= sqt_k[i];
          end
        end
        rob_tail <= rob_tail + robid_t'(n);
        sm_tail <= smt_n; sh_v <= sh_nv; sh_p <= sh_np;
        for (int k = 0; k < 2; k++) if ((NMVL+1)'(smt_n - sm_tail) > (NMVL+1)'(k)) sm_s[NMVL'(sm_tail + (NMVL+1)'(k))] <= sm_ns[k];
      end

      // commit
      ft = fl_tail; fc = fl_chead; vft = vfl_tail; vfc = vfl_chead; smh = sm_head;
      for (int i = 0; i < CW; i++) if (cv[i]) begin
        logic [ROBL-1:0] x;
        x = ROBL'(rob_head + robid_t'(i));
        ftq_head <= rb[x].ftq;
        if (rb[x].smr) smh = smh + 1;
        if (rb[x].rdv) begin 
          amt[rb[x].rd] <= rb[x].pd;
          if (rb[x].pold[PRL]) begin vfl[vft[VPL-1:0]] <= rb[x].pold[VPL-1:0]; vft = vft + 1; vfc = vfc + 1; end
          else begin
            logic sh;
            sh = rb[x].pold == 0;
            for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_p[k] == rb[x].pold) begin sh = 1; sh_pend[k] <= 1; end
            if (!sh) begin fl[ft[PRL-1:0]] <= rb[x].pold; ft = ft + 1; end
            if (!rb[x].mv) fc = fc + 1;
          end
        end
      end
      // one shared register is looked up in the committed map per cycle
      sh_scan <= sh_scan + 1; sm_head <= smh;
      if (shc_go) begin
        if (shc_many) sh_pend[shc] <= 0;
        else begin
          sh_v[shc] <= 0; sh_pend[shc] <= 0;
          if (!shc_one && sh_pend[shc]) begin fl[ft[PRL-1:0]] <= sh_p[shc]; ft = ft + 1; end
        end
      end
      fl_tail <= ft; fl_chead <= fc; vfl_tail <= vft; vfl_chead <= vfc;
      rob_head <= rob_head + robid_t'(nc);
      ck_head <= ck_head + ckid_t'(nbr);

      // the serial vector instruction in flight, if any
      if (cf || (sv_v && kill.valid && younger(sv_rob, kill.rob))) sv_v <= 0;
      else if (sv_v && nc != 0 && sv_rob - rob_head < robid_t'(nc)) sv_v <= 0;
      else if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i] && isser(ru[i])) begin sv_v <= 1; sv_rob <= ru[i].rob; end
      if (trap) vser <= 0;
      else if (cflush && nc == 0 && rbnc[hi] && !rexc[hi]) vser <= 1;
      else for (int i = 0; i < CW; i++) if (cv[i] && isser(rb[ROBL'(rob_head + robid_t'(i))])) vser <= 0;

      // recovery
      if (cf) begin
        rat <= amt; fl_head <= fl_chead; vfl_head <= vfl_chead; sm_tail <= smh; rob_tail <= rob_head; lq_tail <= lq_head; sq_tail <= sq_cp; ck_tail <= ck_head;
      end else if (kill.valid) begin
        rat <= ck_rat[brd_ck[CKL-1:0]]; fl_head <= ck_fl[brd_ck[CKL-1:0]]; vfl_head <= ck_vfl[brd_ck[CKL-1:0]]; sm_tail <= ck_sm[brd_ck[CKL-1:0]]; rob_tail <= kill.rob + 1;
        lq_tail <= ck_lq[brd_ck[CKL-1:0]]; sq_tail <= ck_sq[brd_ck[CKL-1:0]]; ck_tail <= brd_ck + 1;
      end
    end

`ifdef CDAWG_CHECK
  // with nothing in flight, every scalar register but 0 is free or named by the map, not both, and free only once
  // (a shared one may also be waiting for its scan)
  int chk_n = 0, chk_mv = 0; logic chk_said = 0;
  always_ff @(posedge clk) if (!rst) begin
    for (int i = 0; i < CW; i++) if (cv[i] && rb[ROBL'(rob_head + robid_t'(i))].mv) chk_mv = chk_mv + 1;
    if (rob_n == 0 && !cf && fl_head == fl_chead) begin
      logic [NPR-1:0] f, m; logic bad;
      f = '0; m = '0; bad = 0; chk_n = chk_n + 1;
      if (chk_mv >= 1000 && !chk_said) begin chk_said = 1; $display("register check: passed %0d times, over %0d eliminated moves", chk_n, chk_mv); end
      for (logic [PRL:0] k = fl_head; k != fl_tail; k++) begin if (f[fl[k[PRL-1:0]][PRL-1:0]]) bad = 1; f[fl[k[PRL-1:0]][PRL-1:0]] = 1; end
      for (int r = 0; r < NAR; r++) if (!amt[r][PRL]) m[amt[r][PRL-1:0]] = 1;
      for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_pend[k] && !f[sh_p[k][PRL-1:0]]) m[sh_p[k][PRL-1:0]] = 1;
      if (bad || (f & m) != 0 || (f | m) != '1) begin
        $display("FAIL register check at %0d: twice free %b, free and mapped %x, lost %x", chk_n, bad, f & m, ~(f | m)); $finish; end
    end
  end
`endif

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
    else if (!iqf_rdy || !iqv_rdy || (sv_v && vecw)) td_why = 4'd8;
    else if (lqid_t'(lq_tail - lq_head) > lqid_t'(NLQ - DW)) td_why = 4'd9;
    else if (sqid_t'(sq_tail - sq_head) > sqid_t'(NSQ - DW)) td_why = 4'd10;
    else td_why = 4'd11;                                                          // registers or checkpoints
  end
  assign ev[5] = kill.valid; assign ev[6] = |viol_v; assign ev[7] = cf;
  assign ev[8] = ren_go; assign ev[9] = |dqv && !ren_go; assign ev[10] = !(|dqv);
  assign ev[11] = rob_n > robid_t'(NROB - DW); assign ev[12] = !(iqi_rdy && iqm_rdy && iqs_rdy && iqf_rdy);
  assign ev[13] = |dw_busy;                                                       // data page walk under way
  assign ev[14] = head_v && !rdone_a[hi] && hu.fu == FU_LD;                      // the oldest instruction is a load without its data
  assign ev[15] = yst == Y_EX && hop == S_VEC;                                   // a vector instruction runs one element at a time
endmodule

// Compressed-instruction expansion, reusing Wally's decompressor
module rvcexp import cvw::*; (input logic [31:0] i, output logic [31:0] o, output logic ill);
  `include "config.vh"
  `include "parameter-defs.vh"
  decompress #(P) d(.InstrRawD(i), .InstrD(o), .IllegalCompInstrD(ill));
endmodule
