// rob.sv - reorder buffer: the instructions in flight, in program order, kept as groups, and the log of the registers they write
// A group is up to NGS consecutive instructions.  It holds one program counter, one exception, and one special instruction, which
// ends it: a control transfer, a system instruction or a vsetvl.  An instruction itself keeps a few bits.  Registers are in a log
// with an entry for each instruction that writes one, so a store or a branch takes none.  An instruction's number is its group
// and its place there.  The CW oldest instructions are put together again for core.sv, which decides which of them commit.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module rob import ooo_pkg::*; #(parameter int ND = 1, NF = 1, NB = 1) (
  input  logic               clk, rst,
  // dispatch
  input  logic               ren_go,
  input  logic [DW-1:0]      dqv,
  input  uop_t [DW-1:0]      dq,               // as decoded: this decides the numbers
  output robid_t [DW-1:0]    rid,              // the numbers the group being renamed gets
  output logic               ok,               // room for it, in groups and in the log
  output logic               gok,              // in groups
  input  uop_t [DW-1:0]      ru,               // as renamed
  // results
  input  logic [ND-1:0]      dn_v,             // executed
  input  robid_t [ND-1:0]    dn_rob,
  input  logic [NF-1:0]      ff_v,             // floating-point flags
  input  robid_t [NF-1:0]    ff_rob,
  input  logic [NF-1:0][4:0] ff_d,
  input  logic [1:0]         br_v, br_taken, br_misp,      // branches resolved
  input  robid_t [1:0]       br_rob,
  input  xlen_t [1:0]        br_tgt,
  input  logic [NLD:0]       lx_v,             // address exceptions
  input  robid_t [NLD:0]     lx_rob,
  input  xlen_t [NLD:0]      lx_tval,
  input  logic [NLD:0][4:0]  lx_cause,
  input  logic [NB-1:0]      bn_v,             // vector operation needs the serial unit
  input  robid_t [NB-1:0]    bn_rob,
  input  logic [1:0]         viol_v,           // load must be executed again
  input  robid_t [1:0]       viol_rob,
  input  logic [NLQ-1:0]     lost_v,           // so must these, by load queue entry
  input  robid_t [NLQ-1:0]   lost_rob,
  input  logic [NSTD-1:0]    sd_v,             // store data
  input  robid_t [NSTD-1:0]  sd_rob,
  // the instruction at the head, from the serial unit
  input  logic               hd_v, hd_exc, hd_ffv,
  input  logic [4:0]         hd_cause, hd_ff,
  input  xlen_t              hd_tval,
  input  logic               hc_v,             // correct its exception cause, after the page walk made for it
  input  logic [4:0]         hc_cause,
  // commit and recovery
  input  logic [3:0]         nc,
  input  logic               cf,
  input  redir_kill_t        kill,
  output robid_t             rob_head, rob_tail,
  output logic [CW-1:0]      cwv,              // there is such an instruction
  output uop_t [CW-1:0]      cw,
  output rstat_t [CW-1:0]    cr
);
  localparam int NG = 1 << RGL, NRL = 1 << RLL;
  typedef logic [RGL-1:0] gid_t;
  typedef logic [GSL-1:0] sid_t;
  typedef logic [RLL:0]   lid_t;                             // with a wrap bit, as the other queues
  function automatic gid_t gof(input robid_t r); return r[ROBL-1:GSL]; endfunction
  function automatic sid_t sof(input robid_t r); return r[GSL-1:0]; endfunction
  function automatic robid_t nextg(input robid_t r); return {r[ROBL:GSL] + 1'b1, GSL'(0)}; endfunction     // first place of the next group
  // nothing follows these in a group: what comes next may be elsewhere, or they need the group's single set of fields
  function automatic logic ender(input uop_t u);
    return u.fu == FU_BR || u.bt != BT_COND || u.ptaken || u.fu == FU_SYS || (u.vset && u.last);
  endfunction

  // what an instruction keeps
  typedef struct packed {fu_t fu; logic rvc, first, last, isv, vset, log; ftqid_t ftq; logic [3:0] eofs;} slot_t;
  slot_t           sl [NROB];
  logic [NROB-1:0] s_da, s_db, s_rp, s_bn;                  // executed; store data delivered; replay; needs the serial unit
  logic [4:0]      s_ff [NROB];
  // what a group keeps
  logic [GSL:0]    g_n [NG];                                 // instructions so far
  xlen_t           g_pc [NG];                                // of the first
  lid_t            g_lt [NG];                                // end of the log after its last instruction
  logic [NG-1:0]   g_sp;                                     // the last instruction is special, and these are its fields:
  btype_t          g_bt [NG];
  xlen_t           g_tgt [NG];                               // predicted target, then the real one
  logic [NG-1:0]   g_taken, g_misp;
  logic [5:0]      g_op [NG];                                // a system instruction's operation, sources and encoding
  logic [1:0]      g_msize [NG];
  preg_t           g_ps1 [NG], g_ps2 [NG];
  logic [31:0]     g_instr [NG];
  logic [7:0]      g_vt [NG];                                // vtype after its vsetvl
  logic [NG-1:0]   g_ev;                                     // its oldest exception
  sid_t            g_es [NG];
  logic [4:0]      g_cause [NG];
  xlen_t           g_tval [NG];
  // the registers written, oldest first
  typedef struct packed {logic rdv; areg_t rd; preg_t pd, pold; logic mv, smr;} log_t;
  log_t            lg [NRL];
  lid_t            lhead, ltail;
  // for the commit trace only, not part of the design: the encoding of every instruction and the queue entry of a vector store
  logic [31:0]     t_instr [NROB];
  sqid_t           t_sq [NROB];

  // ---- numbers for the group being renamed
  robid_t tail_n;
  always_comb begin
    robid_t t;
    t = rob_tail;
    for (int i = 0; i < DW; i++) begin
      rid[i] = t;
      if (dqv[i]) t = ender(dq[i]) || &t[GSL-1:0] ? nextg(t) : t + 1'b1;
    end
    tail_n = t;
  end
  // every instruction may start a group; the log takes at most one entry each
  wire [RGL:0] gused = rob_tail[ROBL:GSL] - rob_head[ROBL:GSL];
  assign gok = gused <= (RGL+1)'(NG - DW - 1);
  assign ok  = gok && lid_t'(ltail - lhead) <= lid_t'(NRL - DW);

  // ---- the CW oldest instructions
  robid_t [CW:0]   hid;
  logic [CW:0]     hv;
  lid_t            hl [CW+1];                                // log entry of each, if it has one
  always_comb begin
    robid_t h; logic v; lid_t l;
    h = rob_head; v = rob_head != rob_tail; l = lhead;
    for (int i = 0; i <= CW; i++) begin
      hid[i] = h; hv[i] = v; hl[i] = l;
      l = l + lid_t'(v && sl[h[ROBL-1:0]].log);
      // the next one is in the next group once this group is used up and closed
      if ((GSL+1)'(sof(h)) + 1'b1 == g_n[gof(h)] && h[ROBL:GSL] != rob_tail[ROBL:GSL]) h = nextg(h);
      else h = h + 1'b1;
      v = v && h != rob_tail;
    end
  end
  always_comb begin
    for (int i = 0; i < CW; i++) begin
      uop_t u; rstat_t r; slot_t x; gid_t g; sid_t s; log_t e; logic sp; xlen_t pc;
      g = gof(hid[i]); s = sof(hid[i]); x = sl[hid[i][ROBL-1:0]]; e = lg[hl[i][RLL-1:0]];
      sp = g_sp[g] && (GSL+1)'(s) + 1'b1 == g_n[g];
      // its address: that of the group's first instruction and the lengths of those in between
      pc = g_pc[g];
      for (int j = 0; j < (1 << GSL); j++) if (sid_t'(j) < s && sl[{g, sid_t'(j)}].last) pc = pc + (sl[{g, sid_t'(j)}].rvc ? 64'd2 : 64'd4);
      u = '0; r = '0;
      u.rob = hid[i]; u.pc = pc; u.fu = x.fu; u.rvc = x.rvc; u.first = x.first; u.last = x.last; u.isv = x.isv; u.vset = x.vset;
      u.ftq = x.ftq; u.eofs = x.eofs; u.vt = g_vt[g];
      u.instr = t_instr[hid[i][ROBL-1:0]]; u.sq = t_sq[hid[i][ROBL-1:0]];
      if (sp) begin
        u.bt = g_bt[g]; u.ptgt = g_tgt[g]; u.op = g_op[g]; u.msize = g_msize[g]; u.ps1 = g_ps1[g]; u.ps2 = g_ps2[g]; u.instr = g_instr[g];
        r.taken = g_taken[g]; r.misp = g_misp[g]; r.tgt = g_tgt[g];
      end
      if (x.log) begin u.rdv = e.rdv; u.rd = e.rd; u.pd = e.pd; u.pold = e.pold; u.mv = e.mv; u.smr = e.smr; end
      r.done_a = s_da[hid[i][ROBL-1:0]]; r.done_b = s_db[hid[i][ROBL-1:0]]; r.replay = s_rp[hid[i][ROBL-1:0]]; r.bnc = s_bn[hid[i][ROBL-1:0]];
      r.ff = s_ff[hid[i][ROBL-1:0]];
      r.exc = g_ev[g] && g_es[g] == s; r.cause = g_cause[g]; r.tval = g_tval[g];
      cwv[i] = hv[i]; cw[i] = u; cr[i] = r;
    end
  end

  // ---- exceptions: a group keeps the oldest.  Those reported in one cycle: at dispatch, by the memory pipes, by the serial unit
  localparam int NX = DW + NLD + 2;
  logic [NX-1:0]      x_v, x_new, x_win;
  robid_t [NX-1:0]    x_id;
  logic [NX-1:0][4:0] x_cause;
  xlen_t [NX-1:0]     x_tval;
  always_comb begin
    x_new = '0;
    for (int i = 0; i < DW; i++) begin
      x_v[i] = ren_go && dqv[i] && ru[i].exc; x_id[i] = rid[i]; x_cause[i] = ru[i].cause;
      x_tval[i] = ru[i].cause == 5'd2 ? 64'(ru[i].imm) : ru[i].cause inside {5'd1, 5'd12} ? ru[i].pc + 64'(ru[i].imm) : ru[i].cause == 5'd3 ? ru[i].pc : '0;
      x_new[i] = rid[i][ROBL:GSL] != rob_tail[ROBL:GSL] || sof(rob_tail) == '0;       // its group starts in this cycle
    end
    for (int p = 0; p <= NLD; p++) begin x_v[DW+p] = lx_v[p]; x_id[DW+p] = lx_rob[p]; x_cause[DW+p] = lx_cause[p]; x_tval[DW+p] = lx_tval[p]; end
    x_v[NX-1] = hd_v && hd_exc; x_id[NX-1] = rob_head; x_cause[NX-1] = hd_cause; x_tval[NX-1] = hd_tval;
    for (int a = 0; a < NX; a++) begin
      x_win[a] = x_v[a] && (x_new[a] || !g_ev[gof(x_id[a])] || sof(x_id[a]) <= g_es[gof(x_id[a])]);
      for (int b = 0; b < NX; b++)
        if (b != a && x_v[b] && gof(x_id[b]) == gof(x_id[a]) && (sof(x_id[b]) < sof(x_id[a]) || (sof(x_id[b]) == sof(x_id[a]) && b < a))) x_win[a] = 0;
    end
  end

  always_ff @(posedge clk)
    if (rst) begin rob_head <= '0; rob_tail <= '0; lhead <= '0; ltail <= '0; end
    else begin
      lid_t lt;
      for (int p = 0; p < ND; p++) if (dn_v[p]) s_da[dn_rob[p][ROBL-1:0]] <= 1;
      for (int p = 0; p < NF; p++) if (ff_v[p]) s_ff[ff_rob[p][ROBL-1:0]] <= ff_d[p];
      for (int p = 0; p < 2; p++) if (br_v[p]) begin
        g_taken[gof(br_rob[p])] <= br_taken[p]; g_tgt[gof(br_rob[p])] <= br_tgt[p]; g_misp[gof(br_rob[p])] <= br_misp[p];
      end
      for (int p = 0; p <= NLD; p++) if (lx_v[p]) s_da[lx_rob[p][ROBL-1:0]] <= 1;
      for (int p = 0; p < NB; p++) if (bn_v[p]) s_bn[bn_rob[p][ROBL-1:0]] <= 1;
      for (int p = 0; p < 2; p++) if (viol_v[p]) s_rp[viol_rob[p][ROBL-1:0]] <= 1;
      if (|lost_v) for (int i = 0; i < NLQ; i++) if (lost_v[i]) s_rp[lost_rob[i][ROBL-1:0]] <= 1;
      for (int p = 0; p < NSTD; p++) if (sd_v[p]) s_db[sd_rob[p][ROBL-1:0]] <= 1;
      if (hd_v) begin
        s_da[rob_head[ROBL-1:0]] <= 1;
        if (hd_ffv) s_ff[rob_head[ROBL-1:0]] <= hd_ff;
      end
      lt = ltail;
      if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i]) begin
        logic [ROBL-1:0] x; gid_t g;
        x = rid[i][ROBL-1:0]; g = gof(rid[i]);
        sl[x] <= '{ru[i].fu, ru[i].rvc, ru[i].first, ru[i].last, ru[i].isv, ru[i].vset, ru[i].rdv || ru[i].smr, ru[i].ftq, ru[i].eofs};
        s_da[x] <= ru[i].fu == FU_NONE; s_db[x] <= ru[i].fu != FU_ST; s_rp[x] <= 0; s_bn[x] <= 0; s_ff[x] <= '0;
        t_instr[x] <= ru[i].instr; t_sq[x] <= ru[i].sq;
        if (sof(rid[i]) == '0) begin g_pc[g] <= ru[i].pc; g_sp[g] <= 0; g_ev[g] <= 0; end
        g_n[g] <= (GSL+1)'(sof(rid[i])) + 1'b1;
        if (ender(dq[i])) begin
          g_sp[g] <= 1; g_bt[g] <= ru[i].bt; g_tgt[g] <= ru[i].ptgt; g_taken[g] <= 0; g_misp[g] <= 0;
          g_op[g] <= ru[i].op; g_msize[g] <= ru[i].msize; g_ps1[g] <= ru[i].ps1; g_ps2[g] <= ru[i].ps2; g_instr[g] <= ru[i].instr;
        end
        if (ru[i].vset) g_vt[g] <= ru[i].vt;
        if (ru[i].rdv || ru[i].smr) begin lg[lt[RLL-1:0]] <= '{ru[i].rdv, ru[i].rd, ru[i].pd, ru[i].pold, ru[i].mv, ru[i].smr}; lt = lt + 1'b1; end
        g_lt[g] <= lt;
      end
      for (int a = 0; a < NX; a++) if (x_win[a]) begin
        g_ev[gof(x_id[a])] <= 1; g_es[gof(x_id[a])] <= sof(x_id[a]); g_cause[gof(x_id[a])] <= x_cause[a]; g_tval[gof(x_id[a])] <= x_tval[a];
      end
      if (hc_v) g_cause[gof(rob_head)] <= hc_cause;

      // a flush leaves nothing, and what is fetched next starts a group; a misprediction keeps up to its branch, which ends one
      lhead <= hl[nc];
      if (cf) begin rob_head <= nextg(rob_head); rob_tail <= nextg(rob_head); ltail <= lhead; end
      else begin
        rob_head <= hid[nc];
        if (kill.valid) begin rob_tail <= nextg(kill.rob); ltail <= g_lt[gof(kill.rob)]; end
        else if (ren_go) begin rob_tail <= tail_n; ltail <= lt; end
      end
    end

`ifdef CDAWG_CHECK
  // every instruction as it was renamed, to compare with what is put together again
  uop_t shadow [NROB];
  always_ff @(posedge clk) begin
    if (ren_go) for (int i = 0; i < DW; i++) if (dqv[i]) shadow[rid[i][ROBL-1:0]] <= ru[i];
    if (!rst && !cf) for (int i = 0; i < CW; i++) if (cwv[i]) begin
      uop_t a, b; logic bad;
      a = cw[i]; b = shadow[hid[i][ROBL-1:0]];
      bad = a.pc != b.pc || a.fu != b.fu || a.rvc != b.rvc || a.first != b.first || a.last != b.last || a.isv != b.isv || a.vset != b.vset
            || a.ftq != b.ftq || a.eofs != b.eofs || a.bt != b.bt || a.instr != b.instr || a.rdv != b.rdv || a.smr != b.smr
            || (b.rdv && (a.rd != b.rd || a.pd != b.pd || a.pold != b.pold || a.mv != b.mv)) || (b.vset && a.vt != b.vt)
            || (b.bt != BT_COND && b.fu != FU_BR && a.ptgt != b.ptgt) || (b.fu == FU_SYS && (a.op != b.op || a.msize != b.msize || a.ps1 != b.ps1 || a.ps2 != b.ps2))
            || (b.isv && b.fu == FU_ST && a.sq != b.sq);
      if (bad) begin $display("FAIL reorder buffer check: instruction %0d of the oldest, pc %x (renamed at %x), number %x", i, a.pc, b.pc, hid[i]); $finish; end
    end
  end
`endif
endmodule
