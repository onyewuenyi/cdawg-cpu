// rename.sv - register renaming: rename and committed maps, free lists, branch checkpoints; moves, constants and
// instructions without a result are finished here
// Every branch takes a checkpoint, so a misprediction recovers in one cycle.  A checkpoint is given back as soon as its
// branch and all older ones have executed, not when they commit: a load that misses at the head of the reorder buffer then
// does not hold them.  Also hands out load and store queue entries, which are recovered in the same way.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module rename import ooo_pkg::*; (
  input  logic               clk, rst,
  input  logic [DW-1:0]      dqv,              // decoded group
  input  uop_t [DW-1:0]      dq,
  input  need_t              need,             // what it takes at most
  input  robid_t [DW-1:0]    rid,              // their numbers in the reorder buffer
  output uop_t [DW-1:0]      ru,               // the same, renamed
  output logic [DW-1:0]      rk,               // its value is known here and written at once
  output logic [NKC-1:0]     kc_v,             // those values
  output preg_t [NKC-1:0]    kc_p,
  output xlen_t [NKC-1:0]    kc_d,
  input  logic               ren_go,           // it is dispatched
  output logic               regs_ok, ck_ok,   // enough free registers, and checkpoints
  output logic               xr_ok,            // enough scalar ones
  output logic               vn_ok,            // the serial vector unit may have this group: every vector register has one name
  output lqid_t              lq_tail,
  output sqid_t              sq_tail,
  // recovery
  input  logic               cf,               // to the committed state
  input  redir_kill_t        kill,             // to the checkpoint brd_ck
  input  ckid_t              brd_ck,
  input  logic [1:0]         bq_v,             // branches that executed in this cycle
  input  ckid_t [1:0]        bq_ck,            // and their checkpoints
  output logic [8:0]         ck_vt,            // vtype at that branch
  input  lqid_t              lq_head,
  input  sqid_t              sq_cp,
  // commit
  input  logic [CW-1:0]      cv,
  input  uop_t [CW-1:0]      cw,
  output preg_t [NAR-1:0]    amt,              // committed map
  input  logic               rob_empty,
  output logic               cp_v,             // copy a vector register: from the committed one of name cp_r to cp_d
  output logic [4:0]         cp_r,
  output logic [VPL-1:0]     cp_d
);
  preg_t          rat [NAR];
  preg_t          ck_rat [NCK][NAR];
  logic [PRL:0]   ck_fl [NCK];
  lqid_t          ck_lq [NCK];
  sqid_t          ck_sq [NCK];
  ckid_t          ck_head, ck_tail, ckh_n;
  logic [NCK-1:0] ck_done;                 // its branch has executed: nothing recovers to it any more
  always_comb begin
    ckh_n = ck_head;
    for (int k = 0; k < CW; k++) if (ckh_n != ck_tail && ck_done[ckh_n[CKL-1:0]]) ckh_n = ckh_n + 1;
  end
  preg_t          fl [NPR];                // free list ring; recovery just moves the head back
  logic [PRL:0]   fl_head, fl_tail, fl_chead;
  localparam int NFL = NPR - 65, NVF = NVPR - 32;           // free at reset
  logic [VPL-1:0] vfl [NVPR];
  logic [VPL:0]   vfl_head, vfl_tail, vfl_chead, vflh_n, vflh_k [DW], ck_vfl [NCK];
  function automatic preg_t map0(input int r); return r >= AVL ? preg_t'(64) : r >= 64 ? preg_t'(NPR + r - 64) : preg_t'(r); endfunction
  logic [8:0]     ck_vtype [NCK];
  assign ck_vt   = ck_vtype[brd_ck[CKL-1:0]];
  assign xr_ok   = (PRL+1)'(fl_tail - fl_head) >= (PRL+1)'(need.xr);
  assign regs_ok = (VPL+1)'(vfl_tail - vfl_head) >= (VPL+1)'(need.vr) && xr_ok;
  assign ck_ok   = ckid_t'(ck_tail - ck_head) <= ckid_t'(NCK) - ckid_t'(need.br);

  // Loads do the add before them: if the base comes from an add, addi or sh[123]add of the same group, the load takes that
  // instruction's operands and does not wait for it.  The add still executes.  When it overwrites its own operand, the load
  // holds the old register in the same way as a move does.
  // Constants: lui, auipc, li and the link of a jal have a value that is known here, and so has an addi to one of those in the
  // same group (lui+addi, auipc+addi).  Up to NKC a group are written to their new register at once and never issue.
  // An integer operation without a destination (nop, a hint, a jump that fetch has followed) does not issue either.
  // Move elimination: the new name shares the old one's register.  sh_* lists the registers that may have several names; one of
  // those is not freed when a name is overwritten but marked, and a scan of the committed map then decides.  sm_* are the
  // eliminated moves in flight, which that map does not show yet.
  // Vector moves (vmv1r.v to vmv8r.v) need no such list.  When the last committed name of a register is overwritten, nothing in
  // flight can name it either: a move that did would have read a name that is still there.  So each register that a commit
  // overwrites (vq_*) is compared with the 32 committed names a cycle later, and is free if none has it.  Without moves (vsh = 0)
  // it is free at once.
  // The serial vector unit writes registers in place, so there each must have one name.  An instruction for it waits here until the
  // window is empty, while every name that a move gave (vmd) gets a register and a copy of its own.
  logic               vsg, vsh, vun;           // such an instruction is in this group; registers may have several names; undo that
  logic [31:0]        vmd;
  logic [CW-1:0]      vq_v, vq_f;
  logic [VPL-1:0]     vq_p [CW];
  always_comb begin
    vsg = 0;
    for (int i = 0; i < DW; i++) if (dqv[i] && isser(dq[i])) vsg = 1;
    for (int i = 0; i < CW; i++) begin
      vq_f[i] = vq_v[i];
      for (int r = 0; r < 32; r++) if (amt[64+r][VPL-1:0] == vq_p[i]) vq_f[i] = 0;
      for (int j = 0; j < i; j++) if (vq_v[j] && vq_p[j] == vq_p[i]) vq_f[i] = 0;
    end
    cp_r = '0;
    for (int r = 31; r >= 0; r--) if (vmd[r]) cp_r = 5'(r);
  end
  assign vn_ok = !(vsg && vsh);
  assign vun   = vsg && vsh && rob_empty && !cf && !kill.valid && !(|vq_v);
  assign cp_v  = vun && |vmd;
  assign cp_d  = vfl[vfl_head[VPL-1:0]];
  localparam int SHL = $clog2(NSH);
  logic [NSH-1:0]     sh_v, sh_pend, sh_nv, sh_ref, sh_use;
  preg_t              sh_p [NSH], sh_np [NSH];
  logic [SHL-1:0]     sm_s [1 << NMVL], sm_ns [2];
  logic [NMVL:0]      sm_head, sm_tail, smt_n, smt_k [DW], ck_sm [NCK];
  preg_t          rat_n [NAR];
  preg_t          rat_k [DW][NAR];          // map after each instruction of the group
  logic [PRL:0]   flh_n, flh_k [DW];
  lqid_t          lqt_n, lqt_k [DW];
  sqid_t          sqt_n, sqt_k [DW];
  ckid_t          ckt_n;
  xlen_t          kval [DW];
  always_comb begin
    int nk;
    nk = 0; rk = '0; kc_v = '0; kc_p = '0; kc_d = '0;
    rat_n = rat; flh_n = fl_head; lqt_n = lq_tail; sqt_n = sq_tail; ckt_n = ck_tail; vflh_n = vfl_head;
    smt_n = sm_tail; sh_nv = sh_v; sh_np = sh_p; sh_use = '0; sm_ns = '{default: '0};
    for (int i = 0; i < DW; i++) begin
      ru[i] = dq[i];
      ru[i].rob = rid[i];
      ru[i].ps1 = rat_n[dq[i].rs1]; ru[i].ps2 = rat_n[dq[i].rs2]; ru[i].ps3 = rat_n[dq[i].rs3];
      ru[i].ps4 = rat_n[dq[i].rs4]; ru[i].ps5 = rat_n[dq[i].rs5];
      ru[i].lq = lqt_n; ru[i].sq = sqt_n; ru[i].ck = ckt_n;
      ru[i].pd = '0; ru[i].pold = '0;
      ru[i].mv = 0; ru[i].smr = 0; ru[i].ash = 0; kval[i] = '0;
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
        if (dq[i].mv && dq[i].isv) begin
          if (!vsg) begin ru[i].mv = 1; ru[i].fu = FU_NONE; ru[i].pold = rat_n[dq[i].rd]; ru[i].pd = ru[i].ps2; rat_n[dq[i].rd] = ru[i].ps2; end
        end else if (dq[i].mv) begin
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
        if (dq[i].fu == FU_ALU && dq[i].rdv && !dq[i].isv && !ru[i].mv && nk < NKC) begin
          int j; xlen_t im;
          im = {{32{dq[i].imm[31]}}, dq[i].imm}; j = -1;
          for (int k = 0; k < i; k++) if (dqv[k] && dq[k].rdv && dq[k].rd == dq[i].rs1) j = k;
          if (dq[i].op == 6'(A_LINK)) begin rk[i] = 1; kval[i] = dq[i].pc + (dq[i].rvc ? 64'd2 : 64'd4); end
          else if (dq[i].op == 6'(A_ADD) && dq[i].useimm) begin
            if (dq[i].usepc) begin rk[i] = 1; kval[i] = dq[i].pc + im; end
            else if (dq[i].rs1 == 0) begin rk[i] = 1; kval[i] = im; end
            else if (j >= 0 && rk[j] && !dq[i].uw) begin
              rk[i] = 1; kval[i] = kval[j] + im;
              if (dq[i].w) kval[i] = {{32{kval[i][31]}}, kval[i][31:0]};
            end
          end
        end
        if (dq[i].fu == FU_ALU && !dq[i].rdv && !dq[i].isv) ru[i].fu = FU_NONE;
        if (dq[i].rdv && !ru[i].mv) begin
          ru[i].pold = rat_n[dq[i].rd];
          if (isvr(dq[i].rd)) begin ru[i].pd = {1'b1, PRL'(vfl[vflh_n[VPL-1:0]])}; vflh_n = vflh_n + 1; end
          else begin ru[i].pd = fl[flh_n[PRL-1:0]]; flh_n = flh_n + 1; end
          rat_n[dq[i].rd] = ru[i].pd;
          if (rk[i]) begin ru[i].fu = FU_NONE; kc_v[nk] = 1; kc_p[nk] = ru[i].pd; kc_d[nk] = kval[i]; nk = nk + 1; end
        end
        if (dq[i].fu == FU_LD) lqt_n = lqt_n + 1;
        if (dq[i].fu == FU_ST) sqt_n = sqt_n + 1;
        if (dq[i].fu == FU_BR) ckt_n = ckt_n + 1;
      end
      rat_k[i] = rat_n; flh_k[i] = flh_n; vflh_k[i] = vflh_n; smt_k[i] = smt_n; lqt_k[i] = lqt_n; sqt_k[i] = sqt_n;
    end
  end

  // a shared register none of whose names is in flight: free if the committed map no longer names it, ordinary again if it does once
  logic [SHL-1:0] shc, sh_scan;
  logic           shc_go, shc_one, shc_many;
  always_comb begin
    sh_ref = '0;
    for (int k = 0; k < (1 << NMVL); k++) if (NMVL'(NMVL'(k) - sm_head[NMVL-1:0]) < (NMVL+1)'(sm_tail - sm_head)) sh_ref[sm_s[k]] = 1;
    shc = sh_scan;
    for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_pend[k] && !sh_ref[k]) shc = SHL'(k);
    shc_go = sh_v[shc] && !sh_ref[shc] && !(ren_go && sh_use[shc]);
    for (int i = 0; i < CW; i++) if (cv[i] && cw[i].rdv && cw[i].pold == sh_p[shc]) shc_go = 0;
    shc_one = 0; shc_many = 0;
    for (int r = 0; r < 64; r++) if (amt[r] == sh_p[shc]) begin shc_many |= shc_one; shc_one = 1; end
  end

  always_ff @(posedge clk)
    if (rst) begin
      for (int i = 0; i < NAR; i++) begin rat[i] <= map0(i); amt[i] <= map0(i); end
      for (int i = 0; i < NPR; i++) fl[i] <= preg_t'((i + 65) % NPR);
      for (int i = 0; i < NVPR; i++) vfl[i] <= VPL'(i + 32);
      vfl_head <= 0; vfl_chead <= 0; vfl_tail <= (VPL+1)'(NVF); vq_v <= '0; vmd <= '0; vsh <= 0;
      sh_v <= '0; sh_pend <= '0; sm_head <= 0; sm_tail <= 0; sh_scan <= 0;
      fl_head <= 0; fl_chead <= 0; fl_tail <= (PRL+1)'(NFL);
      ck_head <= 0; ck_tail <= 0; lq_tail <= 0; sq_tail <= 0;
    end else begin
      logic [PRL:0] ft, fc; logic [VPL:0] vft, vfc; logic [NMVL:0] smh;
      for (int p = 0; p < 2; p++) if (bq_v[p]) ck_done[bq_ck[p][CKL-1:0]] <= 1;
      // rename and dispatch
      if (ren_go) begin
        rat <= rat_n; fl_head <= flh_n; vfl_head <= vflh_n; lq_tail <= lqt_n; sq_tail <= sqt_n; ck_tail <= ckt_n;
        for (int i = 0; i < DW; i++) if (dqv[i]) begin
          if (ru[i].fu == FU_BR) begin
            ck_rat[ru[i].ck[CKL-1:0]] <= rat_k[i]; ck_fl[ru[i].ck[CKL-1:0]] <= flh_k[i]; ck_vfl[ru[i].ck[CKL-1:0]] <= vflh_k[i]; ck_sm[ru[i].ck[CKL-1:0]] <= smt_k[i]; ck_vtype[ru[i].ck[CKL-1:0]] <= {ru[i].vill, ru[i].vt};
            ck_lq[ru[i].ck[CKL-1:0]] <= lqt_k[i]; ck_sq[ru[i].ck[CKL-1:0]] <= sqt_k[i]; ck_done[ru[i].ck[CKL-1:0]] <= 0;
          end
        end
        sm_tail <= smt_n; sh_v <= sh_nv; sh_p <= sh_np;
        for (int k = 0; k < 2; k++) if ((NMVL+1)'(smt_n - sm_tail) > (NMVL+1)'(k)) sm_s[NMVL'(sm_tail + (NMVL+1)'(k))] <= sm_ns[k];
      end

      // commit
      ft = fl_tail; fc = fl_chead; vft = vfl_tail; vfc = vfl_chead; smh = sm_head;
      for (int i = 0; i < CW; i++) if (cv[i]) begin
        if (cw[i].smr) smh = smh + 1;
        if (cw[i].rdv) begin
          amt[cw[i].rd] <= cw[i].pd;
          if (cw[i].pold[PRL]) begin
            vmd[cw[i].rd[4:0]] <= cw[i].mv; if (!cw[i].mv) vfc = vfc + 1;
            if (!vsh) begin vfl[vft[VPL-1:0]] <= cw[i].pold[VPL-1:0]; vft = vft + 1; end
          end
          else begin
            logic sh;
            sh = cw[i].pold == 0;
            for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_p[k] == cw[i].pold) begin sh = 1; sh_pend[k] <= 1; end
            if (!sh) begin fl[ft[PRL-1:0]] <= cw[i].pold; ft = ft + 1; end
            if (!cw[i].mv) fc = fc + 1;
          end
        end
      end
      for (int i = 0; i < CW; i++) begin
        vq_v[i] <= vsh && cv[i] && cw[i].rdv && cw[i].pold[PRL]; vq_p[i] <= cw[i].pold[VPL-1:0];
        if (vq_f[i]) begin vfl[vft[VPL-1:0]] <= vq_p[i]; vft = vft + 1; end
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
      // not while a branch recovers: the checkpoints after its own are about to be dropped, and some of them have executed
      if (!cf && !kill.valid) ck_head <= ckh_n;

      // a vector register of its own for each name that has shared one; with nothing in flight both maps are the same
      if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i] && dq[i].isv && ru[i].mv) vsh <= 1;
      if (cp_v) begin
        rat[7'd64 + 7'(cp_r)] <= {1'b1, PRL'(cp_d)}; amt[7'd64 + 7'(cp_r)] <= {1'b1, PRL'(cp_d)}; vmd[cp_r] <= 0;
        vfl_head <= vfl_head + 1; vfl_chead <= vfl_chead + 1;
        vq_v[0] <= 1; vq_p[0] <= amt[7'd64 + 7'(cp_r)][VPL-1:0];
      end else if (rob_empty && !ren_go && !(|vmd) && !(|vq_v)) vsh <= 0;

      // recovery
      if (cf) begin
        for (int i = 0; i < NAR; i++) rat[i] <= amt[i];
        fl_head <= fl_chead; vfl_head <= vfl_chead; sm_tail <= smh; lq_tail <= lq_head; sq_tail <= sq_cp; ck_tail <= ck_head;
      end else if (kill.valid) begin
        rat <= ck_rat[brd_ck[CKL-1:0]]; fl_head <= ck_fl[brd_ck[CKL-1:0]]; vfl_head <= ck_vfl[brd_ck[CKL-1:0]]; sm_tail <= ck_sm[brd_ck[CKL-1:0]];
        lq_tail <= ck_lq[brd_ck[CKL-1:0]]; sq_tail <= ck_sq[brd_ck[CKL-1:0]]; ck_tail <= brd_ck + 1;
      end
    end

`ifdef CDAWG_CHECK
  // with nothing in flight, every scalar register but 0 is free or named by the map, not both, and free only once
  // (a shared one may also be waiting for its scan); vector registers the same, and one name each when the serial unit starts
  int chk_n = 0, chk_mv = 0, chk_vn = 0, chk_vm = 0; logic chk_said = 0, chk_vs = 0;
  always_ff @(posedge clk) if (!rst) begin
    for (int i = 0; i < CW; i++) if (cv[i] && cw[i].mv) chk_mv = chk_mv + 1;
    if (rob_empty && !cf && fl_head == fl_chead) begin
      logic [NPR-1:0] f, m; logic bad;
      f = '0; m = '0; bad = 0; chk_n = chk_n + 1;
      if (chk_mv >= 1000 && !chk_said) begin chk_said = 1; $display("register check: passed %0d times, over %0d eliminated moves", chk_n, chk_mv); end
      for (logic [PRL:0] k = fl_head; k != fl_tail; k++) begin if (f[fl[k[PRL-1:0]][PRL-1:0]]) bad = 1; f[fl[k[PRL-1:0]][PRL-1:0]] = 1; end
      for (int r = 0; r < NAR; r++) if (!amt[r][PRL]) m[amt[r][PRL-1:0]] = 1;
      for (int k = 0; k < NSH; k++) if (sh_v[k] && sh_pend[k] && !f[sh_p[k][PRL-1:0]]) m[sh_p[k][PRL-1:0]] = 1;
      if (bad || (f & m) != 0 || (f | m) != '1) begin
        $display("FAIL register check at %0d: twice free %b, free and mapped %x, lost %x", chk_n, bad, f & m, ~(f | m)); $finish; end
    end
    for (int i = 0; i < CW; i++) if (cv[i] && cw[i].mv && cw[i].isv) chk_vm = chk_vm + 1;
    if (rob_empty && !cf && vfl_head == vfl_chead && !(|vq_v)) begin
      logic [NVPR-1:0] f, m; logic bad, two;
      f = '0; m = '0; bad = 0; two = 0; chk_vn = chk_vn + 1;
      if (chk_vm >= 1000 && !chk_vs) begin chk_vs = 1; $display("vector register check: passed %0d times, over %0d eliminated moves", chk_vn, chk_vm); end
      for (logic [VPL:0] k = vfl_head; k != vfl_tail; k++) begin if (f[vfl[k[VPL-1:0]]]) bad = 1; f[vfl[k[VPL-1:0]]] = 1; end
      for (int r = 0; r < 32; r++) begin if (m[amt[64+r][VPL-1:0]]) two = 1; m[amt[64+r][VPL-1:0]] = 1; end
      if (bad || (f & m) != 0 || (f | m) != '1 || (two && !vsh)) begin
        $display("FAIL vector register check at %0d: twice free %b, free and mapped %x, lost %x, two names %b", chk_vn, bad, f & m, ~(f | m), two); $finish; end
    end
  end
`endif
  // decode counted at least what the group takes
  need_regs:  assert property (@(posedge clk) disable iff (rst) ren_go |-> (PRL+1)'(flh_n - fl_head) <= (PRL+1)'(need.xr) && (VPL+1)'(vflh_n - vfl_head) <= (VPL+1)'(need.vr));
  need_queue: assert property (@(posedge clk) disable iff (rst) ren_go |-> lqid_t'(lqt_n - lq_tail) <= lqid_t'(need.ld) && sqid_t'(sqt_n - sq_tail) <= sqid_t'(need.st)
                                                                      && ckid_t'(ckt_n - ck_tail) <= ckid_t'(need.br));
endmodule
