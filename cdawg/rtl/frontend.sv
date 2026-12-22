// frontend.sv - decoupled front end: branch prediction, 32-byte fetch, instruction alignment
//   F2  I-cache / BTB / TAGE read out; next fetch address chosen (taken branches cost no bubble).
//       A block with no taken branch is followed by the next one in the same cycle, unless that is in another page.
//       The I-cache, BTB and TAGE are banked by address bit 5 (cache tags by bit 6), so both reads go to different banks
//   F3  find instruction boundaries, verify direct targets, write the instruction buffer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module frontend import ooo_pkg::*; (
  input  logic            clk, rst,
  input  logic [63:0]     reset_pc,
  input  redir_t          redir,
  input  ftqid_t          ftq_head,            // oldest block still needed by the back end
  input  train_t [1:0]    train,
  output fbe_t [DW-1:0]   ib_out,
  output logic [DW-1:0]   ib_v,
  input  logic [2:0]      ib_pop,
  input  logic            inval,               // FENCE.I
  output logic            req_v,
  output logic [63:0]     req_addr,
  output logic [1:0]      req_id,
  input  logic            req_rdy,
  input  logic            rsp_v,
  input  logic [1:0]      rsp_id,
  input  logic [511:0]    rsp_data,
  // translation
  input  vctx_t           ctx,
  input  pmpcfg_t         pmpcfg,
  input  pmpaddr_t        pmpaddr,
  input  tlbf_t           tlb_flush,
  input  logic            tlb_fflt, tlb_fill,
  input  tlbe_t           tlb_e,
  output logic            walk_v,
  output logic [63:0]     walk_va,
  output logic            ic_wait,             // fetch is waiting for the cache or a translation
  output logic            ev_icmiss, ev_f3redir
);
  // ---------------------------------------------------------------- state
  localparam int BSET = 10, BTAG = 14;
  typedef struct packed {
    logic v; logic [BTAG-1:0] tag; logic [3:0] ofs; btype_t bt; logic [47:0] tgt;
  } btb_t;
  btb_t            btb [NS][1 << BSET];
  logic [63:0]     ras [1 << RASL];
  logic [RASL-1:0] rasp;

  logic            f2_v;
  logic [63:0]     f2_pc;
  hist_t           f2_hist;
  logic [BSET-1:0] f2_bset;

  // fetch target queue: prediction state at the start of every fetch in flight, whether one block or two
  hist_t           ftq_hist [NFTQ];
  logic [RASL-1:0] ftq_rasp [NFTQ];
  logic [63:0]     ftq_rast [NFTQ];
  ftqid_t          ftq_tail;
  wire             ftq_full = (ftq_tail - ftq_head) >= ftqid_t'(NFTQ - 1);

  // ---------------------------------------------------------------- I-cache: 32 KiB, 8 way
  localparam int IW = 8;
  logic [51:0]     itag  [64][IW];
  logic [IW-1:0]   ival  [64];
  logic [255:0]    idat  [64*IW*2];
  logic [2:0]      irep;
  logic            im_v [4], im_sent [4], im_kill [4];
  logic [57:0]     im_line [4];
  logic            ihit, ihit2;              // hit2: the block after this one
  logic [2:0]      iway, iway2;
  logic [255:0]    iblk, iblk2;
  logic            t_hit, t_pf;
  logic [63:0]     f2_pa;
  tlb #(.N(32), .NP(1)) itlb(.clk, .rst, .flush(tlb_flush), .flush_flt(tlb_fflt), .fill_v(tlb_fill), .fill(tlb_e), .ctx, .en(f2_v), .va(f2_pc),
    .acc(2'd2), .hit(t_hit), .pf(t_pf), .pa(f2_pa), .nc());
  assign ic_wait = f2_v && !ihit;
  assign walk_v = f2_v && !t_hit; assign walk_va = f2_pc;
  wire             f2_fpf = t_hit && t_pf;
  wire             f2_flt = t_hit && (t_pf || !is_ram(f2_pa) || !pmp_ok(f2_pa, ctx.prv, 2'd2, pmpcfg, pmpaddr));
  // the next line, in the same page
  wire  [5:0]      f2_set2 = f2_pc[11:6] + 6'd1;
  wire  [63:0]     f2_pa2 = {f2_pa[63:12], f2_set2, 6'b0};
  wire             f2_flt2 = !is_ram(f2_pa2) || !pmp_ok(f2_pa2, ctx.prv, 2'd2, pmpcfg, pmpaddr);
  always_comb begin
    ihit = 0; iway = 0;
    for (int w = 0; w < IW; w++)
      if (t_hit && ival[f2_pc[11:6]][w] && itag[f2_pc[11:6]][w] == f2_pa[63:12]) begin ihit = 1; iway = 3'(w); end
    ihit2 = !f2_pc[5] && ihit; iway2 = iway;
    if (f2_pc[5] && f2_pc[11:6] != 6'h3f && !f2_flt2)
      for (int w = 0; w < IW; w++)
        if (t_hit && ival[f2_set2][w] && itag[f2_set2][w] == f2_pa[63:12]) begin ihit2 = 1; iway2 = 3'(w); end
    iblk = idat[{f2_pc[11:6], iway, f2_pc[5]}]; iblk2 = idat[{f2_pc[5] ? f2_set2 : f2_pc[11:6], iway2, ~f2_pc[5]}];
    if (f2_flt) begin ihit = 1; iblk = '0; end        // nothing to fetch: deliver a faulting block
  end

  function automatic logic line_present(input logic [57:0] l);
    line_present = 0;
    for (int w = 0; w < IW; w++) if (ival[l[5:0]][w] && itag[l[5:0]][w] == l[57:6]) line_present = 1;
    for (int m = 0; m < 4; m++) if (im_v[m] && !im_kill[m] && im_line[m] == l) line_present = 1;
  endfunction

  always_comb begin
    req_v = 0; req_id = 0; req_addr = 0;
    for (int m = 3; m >= 0; m--)
      if (im_v[m] && !im_sent[m]) begin req_v = 1; req_id = 2'(m); req_addr = {im_line[m], 6'b0}; end
  end
  logic [57:0] want [3];
  logic [57:0] f2_line;
  assign f2_line = f2_pa[63:6];
  always_ff @(posedge clk) begin
    ev_icmiss <= 0;
    if (rst) begin
      for (int s = 0; s < 64; s++) ival[s] <= '0;
      for (int m = 0; m < 4; m++) begin im_v[m] <= 0; im_sent[m] <= 0; im_kill[m] <= 0; end
      irep <= 0;
    end else begin
      if (req_v && req_rdy) im_sent[req_id] <= 1;
      if (rsp_v) begin
        im_v[rsp_id] <= 0;
        if (!im_kill[rsp_id] && !inval) begin
          itag[im_line[rsp_id][5:0]][irep] <= im_line[rsp_id][57:6];
          ival[im_line[rsp_id][5:0]][irep] <= 1;
          idat[{im_line[rsp_id][5:0], irep, 1'b0}] <= rsp_data[255:0];
          idat[{im_line[rsp_id][5:0], irep, 1'b1}] <= rsp_data[511:256];
          irep <= irep + 1;
        end
      end
      if (inval) begin
        for (int s = 0; s < 64; s++) ival[s] <= '0;
        for (int m = 0; m < 4; m++) im_kill[m] <= 1;
      end else if (f2_v && t_hit && !f2_flt) begin
        // demand miss, or prefetch of the next two lines
        logic got;
        got = 0;
        for (int k = 0; k < 3; k++)
          if (!got && !line_present(f2_line + 58'(k)) && is_ram({f2_line + 58'(k), 6'b0}) && (k == 0 || f2_line[5:0] + 6'(k) > f2_line[5:0]))
            for (int m = 0; m < 4; m++)
              if (!got && !im_v[m] && (k == 0 || m != 0)) begin      // entry 0 is reserved for demand misses
                got = 1; im_v[m] <= 1; im_sent[m] <= 0; im_kill[m] <= 0; im_line[m] <= f2_line + 58'(k);
                if (k == 0) ev_icmiss <= 1;
              end
      end
    end
  end

  // ---------------------------------------------------------------- F2: predict the next block
  logic [1:0][NS-1:0] tpred;
  logic            cut_v, f2_dual;           // dual: the upper half of the line is fetched too
  logic [4:0]      cut_ofs;                  // halfwords from the start of the first block
  btype_t          cut_bt;
  logic [63:0]     cut_tgt;
  logic            it_v;
  logic [47:0]     it_t;
  always_comb begin
    cut_v = 0; cut_ofs = 5'd15; cut_bt = BT_COND; cut_tgt = '0; f2_dual = 0;
    for (int s = 0; s < NS; s++) begin
      btb_t b;
      b = btb[s][f2_bset];
      if (b.v && b.tag == f2_pc[5+BSET +: BTAG] && b.ofs >= f2_pc[4:1] && (b.bt != BT_COND || tpred[0][s])
          && (!cut_v || b.ofs < cut_ofs[3:0])) begin
        cut_v = 1; cut_ofs = {1'b0, b.ofs}; cut_bt = b.bt;
        cut_tgt = (b.bt == BT_RET) ? ras[rasp] : (it_v && (b.bt == BT_IND || b.bt == BT_ICALL)) ? {{16{it_t[47]}}, it_t} : {{16{b.tgt[47]}}, b.tgt};
      end
    end
    // nothing taken in this block: go on through the next one in the same cycle
    if (!cut_v && ihit && ihit2 && !f2_flt) begin
      logic ind;
      f2_dual = 1; ind = 0;
      for (int s = 0; s < NS; s++) begin
        btb_t b;
        b = btb[s][f2_bset + BSET'(1)];
        if (b.v && b.tag == f2_pc[5+BSET +: BTAG] && (b.bt != BT_COND || tpred[1][s]) && (!cut_v || b.ofs < cut_ofs[3:0])) begin
          cut_v = 1; cut_ofs = {1'b1, b.ofs}; cut_bt = b.bt; ind = b.bt == BT_IND || b.bt == BT_ICALL;
          cut_tgt = (b.bt == BT_RET) ? ras[rasp] : {{16{b.tgt[47]}}, b.tgt};
        end
      end
      // the indirect predictor has looked up only the first block, so such a jump waits for its own cycle
      if (ind) begin f2_dual = 0; cut_v = 0; cut_ofs = 5'd15; cut_bt = BT_COND; end
    end
  end
  wire [63:0]      cut_epc = {f2_pc[63:5] + 59'(cut_ofs[4]), cut_ofs[3:0], 1'b0};

  logic        f3_v, f3_go, f3_fix, f3_fixtaken;
  logic [63:0] f3_fixpc, f3_fixepc;
  btype_t      f3_fixbt;
  logic        f2_go;
  assign f2_go = f2_v && ihit && !ftq_full && (!f3_v || f3_go);

  // state after a redirect: restore the block's snapshot, then replay the transfer that ended it
  logic            rec_v, rec_taken;
  ftqid_t          rec_ftq;
  logic [63:0]     rec_pc, rec_epc;
  btype_t          rec_bt;
  ftqid_t          f3_ftq;
  assign rec_v     = redir.valid | f3_fix;
  assign rec_ftq   = redir.valid ? redir.ftq : f3_ftq;
  assign rec_pc    = redir.valid ? redir.pc : f3_fixpc;
  assign rec_epc   = redir.valid ? redir.epc : f3_fixepc;
  assign rec_bt    = redir.valid ? redir.bt : f3_fixbt;
  assign rec_taken = redir.valid ? redir.istaken : f3_fixtaken;

  logic [63:0]     npc;
  hist_t           nhist;
  logic [RASL-1:0] rp0;
  logic            rop_v;
  btype_t          rop;
  logic [63:0]     rlink;
  always_comb begin
    npc = f2_pc; nhist = f2_hist; rp0 = rasp; rop_v = 0; rop = cut_bt; rlink = cut_epc + 64'd2;
    if (rst) begin npc = reset_pc; nhist = '0; end
    else if (rec_v) begin
      npc = rec_pc;
      nhist = rec_taken ? push_hist(ftq_hist[rec_ftq[FTQL-1:0]], rec_epc, rec_pc) : ftq_hist[rec_ftq[FTQL-1:0]];
      rp0 = ftq_rasp[rec_ftq[FTQL-1:0]]; rop_v = rec_taken; rop = rec_bt; rlink = rec_epc + 64'd2;
    end else if (f2_go) begin
      npc = cut_v ? cut_tgt : {f2_pc[63:5] + (f2_dual ? 59'd2 : 59'd1), 5'b0};
      if (cut_v) nhist = push_hist(f2_hist, cut_epc, cut_tgt);
      rop_v = cut_v;
    end
  end
  tage_mp tage(.clk, .rst, .rpc({npc[63:5], 5'b0}), .rhist(nhist), .pred(tpred),
               .uv(u_v && u_found && u.bt == BT_COND), .upc({u.epc[63:5], 5'b0}), .uhist, .uslot, .utaken(u.taken), .umisp(u.misp));

  ittage ittage(.clk, .rst, .pc({npc[63:5], 5'b0}), .hist(nhist), .hit(it_v), .tgt(it_t),
                .uv(u_v && (u.bt == BT_IND || u.bt == BT_ICALL)), .umisp(u.misp), .upc({u.epc[63:5], 5'b0}), .uhist, .utgt(u.tgt[47:0]));

  always_ff @(posedge clk) begin
    f2_v    <= !rst;
    f2_pc   <= npc;
    f2_hist <= nhist;
    f2_bset <= npc[5 +: BSET];
    if (rst) begin
      rasp <= '0; ftq_tail <= '0; f3_v <= 0;
      for (int i = 0; i < (1 << RASL); i++) ras[i] <= '0;
    end else begin
      if (rec_v) ras[rp0] <= ftq_rast[rec_ftq[FTQL-1:0]];
      rasp <= rp0;
      if (rop_v && (rop == BT_CALL || rop == BT_ICALL)) begin rasp <= rp0 + 1; ras[rp0 + 1'b1] <= rlink; end
      else if (rop_v && rop == BT_RET) rasp <= rp0 - 1;

      if (rec_v) begin
        ftq_tail <= rec_ftq + 1; f3_v <= 0;
      end else begin
        if (f3_go) f3_v <= 0;
        if (f2_go) begin
          f3_v <= 1; ftq_tail <= ftq_tail + 1;
          ftq_hist[ftq_tail[FTQL-1:0]] <= f2_hist;
          ftq_rasp[ftq_tail[FTQL-1:0]] <= rasp;
          ftq_rast[ftq_tail[FTQL-1:0]] <= ras[rasp];
        end
      end
    end
  end

  // ---------------------------------------------------------------- F3: align and check
  localparam int FH2 = 2*FH;
  logic [511:0]  f3_d;
  logic          f3_dual;
  logic [63:0]   f3_pc, f3_tgt;
  logic          f3_cv, f3_flt, f3_fpf;
  logic [4:0]    f3_cofs;
  logic          cy_v, cy_vn;                  // first half of an instruction that straddles blocks
  logic [15:0]   cy_h, cy_hn;
  logic [63:0]   cy_pc, cy_pcn;
  always_ff @(posedge clk)
    if (f2_go) begin
      f3_flt <= f2_flt; f3_fpf <= f2_fpf; f3_d <= {iblk2, iblk}; f3_dual <= f2_dual; f3_pc <= f2_pc; f3_cv <= cut_v; f3_cofs <= cut_ofs; f3_tgt <= cut_tgt; f3_ftq <= ftq_tail;
    end

  typedef struct packed {logic cfi; logic direct; btype_t bt; logic [63:0] ofs;} pre_t;
  function automatic logic islink(input logic [4:0] r); return r == 5'd1 || r == 5'd5; endfunction
  function automatic pre_t predecode(input logic [31:0] i);
    predecode = '0;
    if (i[1:0] == 2'b11) case (i[6:0])
      7'b1101111: predecode = '{1'b1, 1'b1, islink(i[11:7]) ? BT_CALL : BT_JAL,
                                {{44{i[31]}}, i[19:12], i[20], i[30:21], 1'b0}};
      7'b1100111: predecode = '{1'b1, 1'b0, islink(i[11:7]) ? BT_ICALL : islink(i[19:15]) ? BT_RET : BT_IND, 64'b0};
      7'b1100011: predecode = '{1'b1, 1'b1, BT_COND, {{52{i[31]}}, i[7], i[30:25], i[11:8], 1'b0}};
      default: ;
    endcase else case ({i[1:0], i[15:13]})
      5'b01101: predecode = '{1'b1, 1'b1, BT_JAL,
                              {{53{i[12]}}, i[8], i[10:9], i[6], i[7], i[2], i[11], i[5:3], 1'b0}};
      5'b01110, 5'b01111: predecode = '{1'b1, 1'b1, BT_COND, {{56{i[12]}}, i[6:5], i[2], i[11:10], i[4:3], 1'b0}};
      5'b10100: if (i[6:2] == 0 && i[11:7] != 0)
                  predecode = '{1'b1, 1'b0, i[12] ? BT_ICALL : islink(i[11:7]) ? BT_RET : BT_IND, 64'b0};
      default: ;
    endcase
  endfunction

  fbe_t [FH2-1:0] em;
  logic [FH2-1:0] em_v;
  always_comb begin
    logic stop, need;
    logic [15:0] h0;
    logic [63:0] p0, p, t;
    logic [31:0] in;
    logic        e, hi;
    pre_t        d;
    f3_fix = 0; f3_fixpc = '0; f3_fixepc = '0; f3_fixtaken = 0; f3_fixbt = BT_COND;
    em_v = '0; em = '0;
    need = cy_v; h0 = cy_h; p0 = cy_pc; stop = 0;
    for (int h = 0; h < FH2; h++) begin
      p = {f3_pc[63:5] + 59'(h >= FH), 4'(h), 1'b0}; e = 0; in = {16'b0, f3_d[h*16 +: 16]}; d = '0; t = '0; hi = 0;
      if (h >= int'(f3_pc[4:1]) && (h < FH || f3_dual) && !stop) begin
        if (need) begin e = 1; in = {f3_d[h*16 +: 16], h0}; p = p0; need = 0; hi = 1; end
        else if (f3_d[h*16 +: 2] != 2'b11) e = 1;
        else begin need = 1; h0 = f3_d[h*16 +: 16]; p0 = p; end
        em[h].flt = f3_flt; em[h].fpf = f3_fpf; em[h].fhi = hi; em[h].instr = in; em[h].rvc = in[1:0] != 2'b11; em[h].pc = p; em[h].ftq = f3_ftq; em[h].eofs = 4'(h);
        em_v[h] = e;
        if (e) begin d = predecode(in); t = p + d.ofs; end
        if (f3_cv && h == int'(f3_cofs)) begin
          stop = 1;
          f3_fixepc = {f3_pc[63:5] + 59'(h >= FH), 4'(h), 1'b0};
          if (!d.cfi) begin f3_fix = 1; f3_fixpc = f3_fixepc + 64'd2; end    // BTB aliased onto a non-branch
          else begin
            em[h].ptaken = 1; em[h].ptgt = d.direct ? t : f3_tgt;
            if (d.direct && t != f3_tgt) begin f3_fix = 1; f3_fixpc = t; f3_fixtaken = 1; f3_fixbt = d.bt; end
          end
        end else if (d.cfi && (d.bt == BT_JAL || d.bt == BT_CALL || d.bt == BT_RET)) begin
          // an unconditional transfer the BTB missed
          stop = 1; f3_fix = 1; f3_fixtaken = 1; f3_fixbt = d.bt;
          f3_fixpc = d.direct ? t : ftq_rast[f3_ftq[FTQL-1:0]];
          f3_fixepc = {f3_pc[63:5] + 59'(h >= FH), 4'(h), 1'b0};
          em[h].ptaken = 1; em[h].ptgt = f3_fixpc;
        end
      end
    end
    cy_vn = need && !(f3_cv && !f3_fix) && !f3_fixtaken; cy_hn = h0; cy_pcn = p0;
    if (!f3_go) f3_fix = 0;
  end
  assign ev_f3redir = f3_fix && !redir.valid;
  always_ff @(posedge clk)
    if (rst || redir.valid) cy_v <= 0;
    else if (f3_go) begin cy_v <= cy_vn; cy_h <= cy_hn; cy_pc <= cy_pcn; end

  // ---------------------------------------------------------------- instruction buffer
  fbe_t          ib [NIB];
  logic [IBL:0]  ibw, ibr;
  wire  [IBL:0]  ibn = ibw - ibr;
  assign f3_go = f3_v && ibn <= (f3_dual ? (IBL+1)'(NIB - FH2) : (IBL+1)'(NIB - FH));
  always_comb
    for (int i = 0; i < DW; i++) begin
      ib_out[i] = ib[IBL'(ibr + (IBL+1)'(i))];
      ib_v[i]   = ibn > (IBL+1)'(i);
    end
  always_ff @(posedge clk)
    if (rst || redir.valid) begin ibw <= 0; ibr <= 0; end
    else begin
      ibr <= ibr + (IBL+1)'(ib_pop);
      if (f3_go) begin
        logic [IBL:0] w;
        w = ibw;
        for (int h = 0; h < FH2; h++) if (em_v[h]) begin ib[w[IBL-1:0]] <= em[h]; w = w + 1; end
        ibw <= w;
      end
    end

  // ---------------------------------------------------------------- predictor training, from commit
  // A small FIFO absorbs bursts; when it is full, training is dropped, which is harmless.
  train_t       tq [16];
  hist_t        tqh [16];
  logic [4:0]   tqw, tqr;
  train_t       u;
  hist_t        uhist;
  logic         u_v, u_found;
  logic [1:0]   uslot, uvict;
  logic [3:0]   ulf;
  assign u_v = tqw != tqr;
  assign u = tq[tqr[3:0]];
  assign uhist = tqh[tqr[3:0]];
  always_comb begin
    u_found = 0; uslot = 0; uvict = ulf[1:0];
    for (int s = NS-1; s >= 0; s--) begin
      btb_t b;
      b = btb[s][u.epc[5 +: BSET]];
      if (!(b.v && b.tag == u.epc[5+BSET +: BTAG])) uvict = 2'(s);
      else if (b.ofs == u.epc[4:1]) begin u_found = 1; uslot = 2'(s); end
    end
  end
  always_ff @(posedge clk)
    if (rst) begin
      tqw <= 0; tqr <= 0; ulf <= 1;
      for (int s = 0; s < NS; s++) for (int i = 0; i < (1 << BSET); i++) btb[s][i] <= '0;
    end else begin
      logic [4:0] w;
      w = tqw;
      for (int i = 0; i < 2; i++)
        if (train[i].valid && 5'(w - tqr) < 5'd16) begin
          tq[w[3:0]] <= train[i]; tqh[w[3:0]] <= ftq_hist[train[i].ftq[FTQL-1:0]]; w = w + 1;
        end
      tqw <= w;
      if (u_v) begin
        tqr <= tqr + 1;
        ulf <= {ulf[2:0], ulf[3] ^ ulf[2]};
        // only transfers that have been taken get a BTB entry
        if (u.taken) btb[u_found ? uslot : uvict][u.epc[5 +: BSET]] <=
          '{1'b1, u.epc[5+BSET +: BTAG], u.epc[4:1], u.bt, u.tgt[47:0]};
      end
    end
endmodule
