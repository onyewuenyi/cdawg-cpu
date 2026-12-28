// frontend.sv - decoupled front end: branch prediction, 32-byte fetch, instruction alignment
//   F2  I-cache / BTB / TAGE read out; next fetch address chosen (taken branches cost no bubble).
//       A block with no taken branch is followed by the next one in the same cycle, unless that is in another page.
//       The I-cache, BTB and TAGE are banked by address bit 5 (cache tags by bit 6), so both reads go to different banks
//       Two taken branches per cycle (NXL): a table read with block A guesses how the block after A will end, B, and so the block
//       after that, C.  B and C are then read together.  The predictors check the guess in that cycle; if it is wrong C is dropped,
//       so a guess costs bandwidth at worst.  C must be in B's page and not in the same one of 8 cache banks as B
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
  input  logic [DWL-1:0]  ib_pop,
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
  logic [63:0]     ras [1 << RASL];
  logic [RASL-1:0] rasp;

  logic            f2_v;
  logic [63:0]     f2_pc;
  hist_t           f2_hist;
  logic [BSET-1:0] f2_bset;
  logic            f2_two;                   // the second block is the guessed target of the first one's branch, not the next in memory
  logic [63:0]     f2_pc2;                   // second block
  hist_t           f2_hist2;
  logic [3:0]      f2_gofs;                  // where the guess says the first block ends

  // fetch target queue: prediction state at the start of every fetch in flight, whether one block or two
  hist_t           ftq_hist [NFTQ];
  logic [RASL-1:0] ftq_rasp [NFTQ];
  logic [63:0]     ftq_rast [NFTQ];
  ftqid_t          ftq_tail;
  wire             ftq_full = (ftq_tail - ftq_head) >= ftqid_t'(NFTQ - 2);

  // ---------------------------------------------------------------- translation and I-cache
  logic            ihit, ihit2;              // hit2: the block after this one
  logic [255:0]    iblk, iblk2;
  logic            t_hit, t_pf;
  logic [63:0]     f2_pa;
  tlb #(.N(32), .NP(1)) itlb(.clk, .rst, .flush(tlb_flush), .flush_flt(tlb_fflt), .fill_v(tlb_fill), .fill(tlb_e), .ctx, .en(f2_v), .va(f2_pc),
    .acc(2'd2), .hit(t_hit), .pf(t_pf), .pa(f2_pa), .nc(), .span());
  assign ic_wait = f2_v && !ihit;
  assign walk_v = f2_v && !t_hit; assign walk_va = f2_pc;
  wire             f2_fpf = t_hit && t_pf;
  wire             f2_flt = t_hit && (t_pf || !is_ram(f2_pa) || !pmp_ok(f2_pa, ctx.prv, 2'd2, pmpcfg, pmpaddr));
  // the second block, in the same page
  wire  [5:0]      f2_set2 = f2_pc2[11:6];
  wire  [63:0]     f2_pa2 = {f2_pa[63:12], f2_set2, 6'b0};
  wire             f2_flt2 = !is_ram(f2_pa2) || !pmp_ok(f2_pa2, ctx.prv, 2'd2, pmpcfg, pmpaddr);
  icache icache(.clk, .rst, .f2_v, .t_hit, .f2_flt, .f2_flt2, .f2_two, .f2_pc, .f2_pc2, .f2_pa, .ihit, .ihit2, .iblk, .iblk2,
                .inval, .req_v, .req_addr, .req_id, .req_rdy, .rsp_v, .rsp_id, .rsp_data, .ev_icmiss);

  // ---------------------------------------------------------------- F2: predict the next block
  btb_t [NS-1:0]   be1, be2;                 // branches known in the two blocks
  btb btb(.clk, .rst, .set1(f2_bset), .set2(f2_pc2[5 +: BSET]), .be1, .be2, .u_v, .u, .u_found, .u_new, .uslot,
          .nb_v(ev_f3redir && !f3_fixtaken), .nb_pc(f3_fixepc));
  logic [1:0][NS-1:0] tpred;
  logic            cut_v, f2_dual;           // dual: the upper half of the line is fetched too
  logic [4:0]      cut_ofs;                  // halfwords from the start of the first block
  btype_t          cut_bt;
  logic [63:0]     cut_tgt;
  logic            it_v, it_v2;
  logic [47:0]     it_t, it_t2;
  // when two branches are followed: the first one, and the return stack's top after it
  logic            c1_v;                     // taken branch in the first block
  logic [3:0]      c1_ofs;
  btype_t          c1_bt;
  logic [63:0]     c1_epc, c1_tgt, c1_top;
  // The first taken branch from a halfword on, among the slots of a block.  Which slot comes before which is found while the direction
  // predictor, the slower part, is still at work, so that the loop to the next fetch address hardly depends on the number of slots
  function automatic logic [NS-1:0] first(input btb_t [NS-1:0] b, input logic [BTAG-1:0] tag, input logic [3:0] from, input logic [NS-1:0] dir);
    logic [NS-1:0] t;
    for (int s = 0; s < NS; s++) t[s] = b[s].v && b[s].tag == tag && b[s].ofs >= from && (b[s].bt != BT_COND || dir[s]);
    first = t;
    for (int s = 0; s < NS; s++) for (int j = 0; j < NS; j++) if (t[j] && (j < s ? b[j].ofs <= b[s].ofs : b[j].ofs < b[s].ofs)) first[s] = 0;
  endfunction
  function automatic logic isind(input btype_t t); return t == BT_IND || t == BT_ICALL; endfunction
  always_comb begin
    logic [NS-1:0] w1, w2;
    btb_t          b1, b2;
    w1 = first(be1, f2_pc[5+BSET +: BTAG], f2_pc[4:1], tpred[0]);
    w2 = first(be2, f2_pc2[5+BSET +: BTAG], f2_two ? f2_pc2[4:1] : 4'd0, tpred[1]);
    b1 = '0; b2 = '0;
    for (int s = 0; s < NS; s++) begin b1 |= be1[s] & {$bits(btb_t){w1[s]}}; b2 |= be2[s] & {$bits(btb_t){w2[s]}}; end
    c1_v = |w1; c1_ofs = c1_v ? b1.ofs : 4'd15; c1_bt = b1.bt; c1_epc = {f2_pc[63:5], c1_ofs, 1'b0};
    c1_tgt = !c1_v ? '0 : b1.bt == BT_RET ? ras[rasp] : it_v && isind(b1.bt) ? {{16{it_t[47]}}, it_t} : {{16{b1.tgt[47]}}, b1.tgt};
    c1_top = !f2_two ? ras[rasp] : c1_bt inside {BT_CALL, BT_ICALL} ? c1_epc + 64'd2 : c1_bt == BT_RET ? ras[RASL'(rasp - 1'b1)] : ras[rasp];
    cut_v = c1_v; cut_ofs = {1'b0, c1_ofs}; cut_bt = c1_bt; cut_tgt = c1_tgt; f2_dual = 0;
    // nothing taken in this block, or taken to where the guess said: go on through the second one in the same cycle.  The small core's
    // indirect predictor has looked up only the first block, so an indirect jump in the second waits for its own cycle
    if ((f2_two ? c1_v && c1_ofs == f2_gofs && c1_tgt == f2_pc2 : !c1_v) && ihit && ihit2 && !f2_flt && !(NXL == 0 && isind(b2.bt))) begin
      f2_dual = 1; cut_v = |w2; cut_ofs = {1'b1, cut_v ? b2.ofs : 4'd15}; cut_bt = b2.bt;
      cut_tgt = !cut_v ? '0 : b2.bt == BT_RET ? c1_top : it_v2 && isind(b2.bt) ? {{16{it_t2[47]}}, it_t2} : {{16{b2.tgt[47]}}, b2.tgt};
    end
  end
  wire [63:0]      cut_epc = {cut_ofs[4] ? f2_pc2[63:5] : f2_pc[63:5], cut_ofs[3:0], 1'b0};
  wire             f2_pair = f2_dual && f2_two;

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
      npc = cut_v ? cut_tgt : {(f2_dual ? f2_pc2[63:5] : f2_pc[63:5]) + 59'd1, 5'b0};
      nhist = f2_pair ? f2_hist2 : f2_hist;
      if (cut_v) nhist = push_hist(nhist, cut_epc, cut_tgt);
      rop_v = cut_v;
    end
  end
  // the guess for the block at npc, read with the one being fetched now
  logic            ntwo;
  logic [63:0]     npc2;
  hist_t           nhist2;
  logic [3:0]      ngofs;
  two_taken_pred two_taken(.clk, .rst, .f2_go, .rec_v, .f2_v, .f2_pc, .f2_pc2, .f2_hist2, .c1_v, .c1_ofs, .c1_tgt, .npc, .nhist, .ntwo, .ngofs, .npc2, .nhist2);
  tage_mp tage(.clk, .rst, .rpc({npc[63:5], 5'b0}), .rhist(nhist), .rpc2({npc2[63:5], 5'b0}), .rhist2(nhist2), .pred(tpred),
               .uv(u_v && u_found && u.bt == BT_COND), .upc({u.epc[63:5], 5'b0}), .uhist, .uslot, .utaken(u.taken), .umisp(u.misp), .unew(u_new && u.bt == BT_COND));

  ittage ittage(.clk, .rst, .pc({npc[63:5], 5'b0}), .hist(nhist), .hit(it_v), .tgt(it_t),
                .pc2({npc2[63:5], 5'b0}), .hist2(nhist2), .hit2(it_v2), .tgt2(it_t2),
                .uv(u_v && (u.bt == BT_IND || u.bt == BT_ICALL)), .umisp(u.misp), .upc({u.epc[63:5], 5'b0}), .uhist, .utgt(u.tgt[47:0]));

  always_ff @(posedge clk) begin
    f2_v    <= !rst;
    f2_pc   <= npc;
    f2_hist <= nhist;
    f2_bset <= npc[5 +: BSET];
    f2_pc2  <= npc2; f2_hist2 <= nhist2;
    if (rst || rec_v || f2_go) begin f2_two <= ntwo && !rst; f2_gofs <= ngofs; end
    if (rst) begin
      rasp <= '0; ftq_tail <= '0; f3_v <= 0;
      for (int i = 0; i < (1 << RASL); i++) ras[i] <= '0;
    end else begin
      if (rec_v) ras[rp0] <= ftq_rast[rec_ftq[FTQL-1:0]];
      begin
        logic [RASL-1:0] r;
        r = rp0;
        if (!rec_v && f2_go && f2_pair) begin
          if (c1_bt inside {BT_CALL, BT_ICALL}) begin r = r + 1; ras[r] <= c1_epc + 64'd2; end else if (c1_bt == BT_RET) r = r - 1;
        end
        if (rop_v && (rop == BT_CALL || rop == BT_ICALL)) begin r = r + 1; ras[r] <= rlink; end
        else if (rop_v && rop == BT_RET) r = r - 1;
        rasp <= r;
      end

      if (rec_v) begin
        ftq_tail <= rec_ftq + 1; f3_v <= 0;
      end else begin
        if (f3_go) f3_v <= 0;
        if (f2_go) begin
          f3_v <= 1; ftq_tail <= ftq_tail + (f2_pair ? ftqid_t'(2) : ftqid_t'(1));
          ftq_hist[ftq_tail[FTQL-1:0]] <= f2_hist;
          ftq_rasp[ftq_tail[FTQL-1:0]] <= rasp;
          ftq_rast[ftq_tail[FTQL-1:0]] <= ras[rasp];
          if (f2_pair) begin                 // the second block has an entry of its own
            ftq_hist[FTQL'(ftq_tail + 1'b1)] <= f2_hist2; ftq_rast[FTQL'(ftq_tail + 1'b1)] <= c1_top;
            ftq_rasp[FTQL'(ftq_tail + 1'b1)] <= c1_bt inside {BT_CALL, BT_ICALL} ? rasp + 1'b1 : c1_bt == BT_RET ? rasp - 1'b1 : rasp;
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------- F3: align and check
  localparam int FH2 = 2*FH;
  logic           f3_dual;
  ftqid_t         f3_ftq1;                      // of the first block; f3_ftq is that of the block that needs correcting
  fbe_t [FH2-1:0] em;
  logic [FH2-1:0] em_v;
  logic [1:0][63:0] rast;
  assign rast = {ftq_rast[FTQL'(f3_ftq1 + 1'b1)], ftq_rast[f3_ftq1[FTQL-1:0]]};
  fetch_align align(.clk, .rst, .flush(redir.valid), .go(f2_go), .f2_flt, .f2_fpf, .iblk, .iblk2, .f2_dual, .f2_pair, .f2_pc, .f2_pc2, .c1_ofs, .cut_v, .cut_ofs, .cut_tgt, .f2_ftq(ftq_tail),
                    .f3_go, .rast, .f3_dual, .f3_ftq1, .em, .em_v, .f3_fix, .f3_fixtaken, .f3_fixpc, .f3_fixepc, .f3_fixbt, .f3_ftq);
  assign ev_f3redir = f3_fix && !redir.valid;

  // ---------------------------------------------------------------- instruction buffer
  logic [IBL:0]  ibn;
  assign f3_go = f3_v && ibn <= (f3_dual ? (IBL+1)'(NIB - FH2) : (IBL+1)'(NIB - FH));
  ibuf ibuf(.clk, .rst, .flush(redir.valid), .push(f3_go), .em, .em_v, .ib_pop, .ib_out, .ib_v, .ibn);

  // ---------------------------------------------------------------- predictor training, from commit
  // A small FIFO absorbs bursts; when it is full, training is dropped, which is harmless.
  train_t       tq [16];
  hist_t        tqh [16];
  logic [4:0]   tqw, tqr;
  train_t       u;
  hist_t        uhist;
  logic         u_v, u_found, u_new;
  logic [2:0]   uslot;
  assign u_v = tqw != tqr;
  assign u = tq[tqr[3:0]];
  assign uhist = tqh[tqr[3:0]];
  always_ff @(posedge clk)
    if (rst) begin
      tqw <= 0; tqr <= 0;
    end else begin
      logic [4:0] w;
      w = tqw;
      for (int i = 0; i < 2; i++)
        if (train[i].valid && 5'(w - tqr) < 5'd16) begin
          tq[w[3:0]] <= train[i]; tqh[w[3:0]] <= ftq_hist[train[i].ftq[FTQL-1:0]]; w = w + 1;
        end
      tqw <= w;
      if (u_v) tqr <= tqr + 1;
    end
endmodule
