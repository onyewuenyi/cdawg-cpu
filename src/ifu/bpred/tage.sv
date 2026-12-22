///////////////////////////////////////////
// tage.sv
//
// Purpose: TAGE (TAgged GEometric history length) direction predictor.
//          A bimodal base predictor backed by NT tagged tables indexed with geometrically
//          increasing global history lengths.  The longest-history table whose tag matches
//          provides the prediction.  See Seznec & Michaud, "A case for (partially) TAgged
//          GEometric history length branch prediction", JILP 2006.
//
// Drop-in replacement for gshare.sv.  Tables are read synchronously with PCNextF, so they
// map to SRAM; tags are compared in Fetch.  The indices, tags and entries read in Fetch
// travel with the branch and are used to update the tables in Memory, so an update always
// lands on the entry that made the prediction, even if the speculative history was wrong.
//
// A component of the CORE-V-WALLY configurable RISC-V project.
// https://github.com/openhwfoundation/cvw
//
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
////////////////////////////////////////////////////////////////////////////////////////////////

module tage import cvw::*; #(parameter cvw_t P,
                             parameter XLEN,
                             parameter k = 10) (     // log2 of base predictor entries; tagged tables have half as many
  input  logic            clk,
  input  logic            reset,
  input  logic            StallF, StallD, StallE, StallM, StallW,
  input  logic            FlushD, FlushE, FlushM, FlushW,
  output logic [1:0]      BPDirF,                    // [1] is the predicted direction
  output logic            BPDirWrongE,
  input  logic            BPWrongE,                  // fetch is being redirected by the branch in Execute
  input  logic [XLEN-1:0] PCNextF,
  input  logic            BPBranchF, BranchD, BranchE, BranchM, PCSrcE
);

  localparam NT      = 6;                            // number of tagged tables
  localparam IDX     = k - 1;                        // log2 of entries in each tagged table
  localparam TAG     = 9;
  localparam HMAX    = 130;                          // longest history
  localparam ENTRY   = TAG + 3 + 2;                  // {tag, ctr, useful}
  // history length of each table, shortest first
  function automatic int hlen(input int t);
    case (t)
      0:       hlen = 5;
      1:       hlen = 10;
      2:       hlen = 19;
      3:       hlen = 36;
      4:       hlen = 68;
      default: hlen = HMAX;
    endcase
  endfunction

  // XOR-fold the low len bits of the history into w bits
  function automatic logic [15:0] fold(input logic [HMAX-1:0] h, input int len, input int w);
    fold = '0;
    for (int i = 0; i < len; i++) fold[i % w] = fold[i % w] ^ h[i];
  endfunction

  typedef struct packed {
    logic [NT-1:0][IDX-1:0]    Idx;
    logic [NT-1:0][TAG-1:0]    Tag;
    logic [k-1:0]              BaseIdx;
  } lookup_t;

  typedef struct packed {
    logic [NT-1:0][2:0]        Ctr;
    logic [NT-1:0][1:0]        U;
    logic [1:0]                Base;
    logic                      Hit;                  // some tagged table matched
    logic [2:0]                Prov;                 // matching table with the longest history
    logic                      ProvPred, AltPred, ProvWeak, Pred;
  } pred_t;

  logic [HMAX-1:0]             GHRNextF, GHRF, GHRD, GHRE, GHRM;   // bit 0 is the most recent branch
  logic                        PCSrcM;
  lookup_t                     LookupNextF, LookupF, LookupD, LookupE, LookupM;
  pred_t                       PredF, PredD, PredE, PredM;
  logic [NT-1:0][ENTRY-1:0]    EntryF;
  logic [1:0]                  BaseF;
  logic [NT-1:0]               HitF;
  logic [3:0]                  UseAlt;               // prefer the alternate prediction over newly allocated entries

  ///////////////////////////////////////////////////////////////////////////////
  // Speculative global history: committed history plus every branch in flight.
  // When Execute redirects fetch, the branches in F and D are on the wrong path and are left out.
  ///////////////////////////////////////////////////////////////////////////////
  assign GHRE     = BranchM   ? {GHRM[HMAX-2:0], PCSrcM}     : GHRM;
  assign GHRD     = BranchE   ? {GHRE[HMAX-2:0], PCSrcE}     : GHRE;
  assign GHRF     = BranchD   ? {GHRD[HMAX-2:0], PredD.Pred} : GHRD;
  assign GHRNextF = BPWrongE  ? GHRD :
                    BPBranchF ? {GHRF[HMAX-2:0], PredF.Pred} : GHRF;
  flopenr  #(HMAX) GHRReg(clk, reset, ~StallW & ~FlushW & BranchM, {GHRM[HMAX-2:0], PCSrcM}, GHRM);
  flopenrc #(1)    PCSrcMReg(clk, reset, FlushM, ~StallM, PCSrcE, PCSrcM);

  ///////////////////////////////////////////////////////////////////////////////
  // Lookup
  ///////////////////////////////////////////////////////////////////////////////
  assign LookupNextF.BaseIdx = PCNextF[k:1];
  for (genvar t = 0; t < NT; t++) begin : table_
    localparam H = hlen(t);
    logic [15:0] FoldIdx, FoldTag, FoldTag2;
    logic        WriteEn;
    logic [ENTRY-1:0] WriteEntry;

    assign FoldIdx  = fold(GHRNextF, H, IDX);
    assign FoldTag  = fold(GHRNextF, H, TAG);
    assign FoldTag2 = fold(GHRNextF, H, TAG-1);
    assign LookupNextF.Idx[t] = PCNextF[IDX:1] ^ PCNextF[2*IDX:IDX+1] ^ (PCNextF[IDX:1] >> (t+1)) ^ FoldIdx[IDX-1:0];
    assign LookupNextF.Tag[t] = PCNextF[TAG:1] ^ PCNextF[2*TAG:TAG+1] ^ FoldTag[TAG-1:0] ^ {FoldTag2[TAG-2:0], 1'b0};

    ram2p1r1wbe #(.USE_SRAM(0), .DEPTH(2**IDX), .WIDTH(ENTRY)) TaggedTable(.clk,
      .ce1(~StallF), .ce2(~StallW & ~FlushW),
      .ra1(LookupNextF.Idx[t]), .rd1(EntryF[t]),
      .wa2(LookupM.Idx[t]), .wd2(WriteEntry), .we2(WriteEn), .bwe2('1));

    assign PredF.Ctr[t] = EntryF[t][4:2];
    assign PredF.U[t]   = EntryF[t][1:0];
    assign HitF[t]      = EntryF[t][ENTRY-1:5] == LookupF.Tag[t];

    // Update: the provider is trained, or a new entry is allocated, or a useful entry ages
    logic [2:0] NewCtr;
    logic [1:0] NewU;
    logic       IsProv;
    assign IsProv = PredM.Hit & (PredM.Prov == 3'(t));
    always_comb begin
      NewCtr = PredM.Ctr[t];
      NewU   = PredM.U[t];
      if (IsProv) begin
        if (PCSrcM & PredM.Ctr[t] != 3'd7)       NewCtr = PredM.Ctr[t] + 3'd1;
        else if (~PCSrcM & PredM.Ctr[t] != 3'd0) NewCtr = PredM.Ctr[t] - 3'd1;
        if (PredM.ProvPred != PredM.AltPred) begin
          if (PredM.ProvPred == PCSrcM & PredM.U[t] != 2'd3)      NewU = PredM.U[t] + 2'd1;
          else if (PredM.ProvPred != PCSrcM & PredM.U[t] != 2'd0) NewU = PredM.U[t] - 2'd1;
        end
      end else if (AllocM[t]) begin
        NewCtr = PCSrcM ? 3'd4 : 3'd3;
        NewU   = 2'd0;
      end else if (AgeM[t]) NewU = PredM.U[t] - 2'd1;
    end
    assign WriteEn    = BranchM & (IsProv | AllocM[t] | AgeM[t]);
    // an aged entry belongs to another branch, so keep the tag it was read with
    assign WriteEntry = {(IsProv | AllocM[t]) ? LookupM.Tag[t] : OldTagM[t], NewCtr, NewU};
  end

  ram2p1r1wbe #(.USE_SRAM(P.USE_SRAM), .DEPTH(2**k), .WIDTH(2)) BaseTable(.clk,
    .ce1(~StallF), .ce2(~StallW & ~FlushW),
    .ra1(LookupNextF.BaseIdx), .rd1(BaseF),
    .wa2(LookupM.BaseIdx), .wd2(NewBaseM), .we2(BranchM & ~PredM.Hit), .bwe2(1'b1));

  flopenr #($bits(lookup_t)) LookupFReg(clk, reset, ~StallF, LookupNextF, LookupF);

  // Longest match provides; the next longest (or the base) is the alternate
  always_comb begin
    PredF.Base     = BaseF;
    PredF.Hit      = 1'b0;
    PredF.Prov     = '0;
    PredF.ProvPred = BaseF[1];
    PredF.AltPred  = BaseF[1];
    PredF.ProvWeak = 1'b0;
    for (int t = 0; t < NT; t++)
      if (HitF[t]) begin
        PredF.AltPred  = PredF.ProvPred;
        PredF.ProvPred = PredF.Ctr[t][2];
        PredF.ProvWeak = (PredF.Ctr[t] == 3'd3 | PredF.Ctr[t] == 3'd4) & (PredF.U[t] == 2'd0);
        PredF.Hit      = 1'b1;
        PredF.Prov     = 3'(t);
      end
    PredF.Pred = (PredF.ProvWeak & UseAlt[3]) ? PredF.AltPred : PredF.ProvPred;
  end
  assign BPDirF = {2{PredF.Pred}};

  ///////////////////////////////////////////////////////////////////////////////
  // Carry the lookup down the pipeline
  ///////////////////////////////////////////////////////////////////////////////
  logic [NT-1:0][TAG-1:0] OldTagF, OldTagD, OldTagE, OldTagM;
  for (genvar t = 0; t < NT; t++) assign OldTagF[t] = EntryF[t][ENTRY-1:5];
  localparam CARRY = $bits(lookup_t) + $bits(pred_t) + NT*TAG;
  flopenrc #(CARRY) CarryDReg(clk, reset, FlushD, ~StallD, {LookupF, PredF, OldTagF}, {LookupD, PredD, OldTagD});
  flopenrc #(CARRY) CarryEReg(clk, reset, FlushE, ~StallE, {LookupD, PredD, OldTagD}, {LookupE, PredE, OldTagE});
  flopenrc #(CARRY) CarryMReg(clk, reset, FlushM, ~StallM, {LookupE, PredE, OldTagE}, {LookupM, PredM, OldTagM});

  assign BPDirWrongE = (PCSrcE != PredE.Pred) & BranchE;

  ///////////////////////////////////////////////////////////////////////////////
  // Allocation: on a misprediction, claim one not-useful entry in a longer-history table.
  // A pseudo-random bit sometimes skips the first candidate so that branches spread out.
  // If every candidate is useful, age them all.
  ///////////////////////////////////////////////////////////////////////////////
  logic [NT-1:0] LongerM, FreeM, AllocM, AgeM;
  logic [NT-1:0] FirstM, SecondM;
  logic          WrongM;
  logic [7:0]    LFSR;
  logic [1:0]    NewBaseM;

  assign WrongM = PredM.Pred != PCSrcM;
  for (genvar t = 0; t < NT; t++) begin : alloc
    assign LongerM[t] = ~PredM.Hit | (t > int'(PredM.Prov));
    assign FreeM[t]   = LongerM[t] & (PredM.U[t] == 2'd0);
  end
  assign FirstM  = FreeM & (~FreeM + 1'b1);
  assign SecondM = (FreeM & ~FirstM) & (~(FreeM & ~FirstM) + 1'b1);
  assign AllocM  = ~WrongM ? '0 : (LFSR[1:0] == 2'b00 & |SecondM) ? SecondM : FirstM;
  assign AgeM    = (WrongM & ~|FreeM) ? LongerM : '0;

  satCounter2 BaseUpdate(.BrDir(PCSrcM), .OldState(PredM.Base), .NewState(NewBaseM));

  always_ff @(posedge clk)
    if (reset) begin
      LFSR   <= 8'h1;
      UseAlt <= 4'd8;
    end else if (BranchM & ~StallW & ~FlushW) begin
      LFSR <= {LFSR[6:0], LFSR[7] ^ LFSR[5] ^ LFSR[4] ^ LFSR[3]};
      if (PredM.ProvWeak & PredM.ProvPred != PredM.AltPred) begin
        if (PredM.AltPred == PCSrcM & UseAlt != 4'd15)     UseAlt <= UseAlt + 4'd1;
        else if (PredM.AltPred != PCSrcM & UseAlt != 4'd0) UseAlt <= UseAlt - 4'd1;
      end
    end
endmodule
