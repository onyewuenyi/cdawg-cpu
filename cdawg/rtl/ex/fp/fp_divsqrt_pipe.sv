// fp_divsqrt_pipe.sv - floating-point divide and square root, built from Wally's FPU datapath units: iterative, one at a time
// Wally's fctrl decodes the instruction one cycle before the operands arrive.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module fp_divsqrt_pipe import cvw::*; (
  input  logic        clk, rst,
  input  logic        start, kill,
  input  logic [2:0]  frm,
  input  logic [31:0] instr,
  input  logic [63:0] a, b,
  output logic        busy, done,     // done for one cycle
  output logic [63:0] y,
  output logic [4:0]  fl
);
  `include "config.vh"
  `include "parameter-defs.vh"
  logic [31:0] ih;
  logic [63:0] ah, bh;
  logic        s1, s2, m, FDone, FBusy, IFStart;
  logic [2:0]  FrmM, OpE, OpM;
  logic [1:0]  FmtE, FmtM, PpM;
  logic        ActE, XEn, YEn;
  fctrl #(P) ctl(.clk, .reset(rst), .StallE(1'b0), .StallM(1'b0), .StallW(1'b0), .FlushE(1'b0), .FlushM(1'b0), .FlushW(1'b0),
    .IntDivE(1'b0), .FRM_REGW(frm), .STATUS_FS(2'b11), .FDivBusyE(1'b0), .InstrD(ih), .Funct7D(ih[31:25]), .OpD(ih[6:0]),
    .Rs2D(ih[24:20]), .Funct3D(ih[14:12]), .XEnD(), .YEnD(), .ZEnD(), .XEnE(XEn), .YEnE(YEn), .ZEnE(), .FCvtIntE(), .FCvtIntW(),
    .FrmE(), .FrmM, .FmtE, .FmtM, .OpCtrlE(OpE), .OpCtrlM(OpM), .FpLoadStoreM(), .PostProcSelE(), .PostProcSelM(PpM), .FResSelE(),
    .FResSelM(), .FResSelW(), .FPUActiveE(ActE), .ZfaE(), .ZfaM(), .ZfaFRoundNXE(), .FRegWriteE(), .FRegWriteM(), .FRegWriteW(),
    .FWriteIntE(), .FWriteIntM(), .Adr1D(), .Adr2D(), .Adr3D(), .Adr1E(), .Adr2E(), .Adr3E(), .IllegalFPUInstrD(), .FDivStartE(), .IDivStartE());

  logic                 Xs, Ys, XNaN, YNaN, XSNaN, YSNaN, XZero, YZero, XInf, YInf, sticky;
  logic [P.NE-1:0]      Xe, Ye;
  logic [P.NF:0]        Xm, Ym;
  logic [P.NE-2:0]      Bias;
  logic [P.LOGFLEN-1:0] Nf;
  logic [P.NE+1:0]      Ue;
  logic [P.DIVb:0]      Um;
  unpack #(P) unpack(.X(ah), .Y(bh), .Z('0), .Fmt(FmtE), .XEn, .YEn, .ZEn(1'b0), .FPUActive(ActE), .Xs, .Ys, .Zs(), .Xe, .Ye, .Ze(),
    .Xm, .Ym, .Zm(), .XNaN, .YNaN, .ZNaN(), .XSNaN, .YSNaN, .ZSNaN(), .XSubnorm(), .XZero, .YZero, .ZZero(), .XInf, .YInf, .ZInf(),
    .XExpMax(), .XPostBox(), .Bias, .Nf);
  fdivsqrt #(P) div(.clk, .reset(rst), .FmtE, .XsE(Xs), .XmE(Xm), .YmE(Ym), .XeE(Xe), .YeE(Ye), .XInfE(XInf), .YInfE(YInf),
    .XZeroE(XZero), .YZeroE(YZero), .XNaNE(XNaN), .YNaNE(YNaN), .BiasE(Bias), .NfE(Nf), .FDivStartE(s2), .IDivStartE(1'b0),
    .StallM(1'b0), .FlushE(kill), .SqrtE(OpE[0]), .SqrtM(OpM[0]), .ForwardedSrcAE('0), .ForwardedSrcBE('0), .Funct3E('0), .Funct3M('0),
    .IntDivE(1'b0), .W64E(1'b0), .DivStickyM(sticky), .FDivBusyE(FBusy), .IFDivStartE(IFStart), .FDivDoneE(FDone), .UeM(Ue), .UmM(Um),
    .FIntDivResultM());
  logic [63:0] ppr;
  logic [4:0]  ppf;
  // the operands are held for the whole operation, so the unpacked values can feed the rounder directly
  postprocess #(P) post(.Xs, .Ys, .Xm, .Ym, .Zm('0), .Frm(FrmM), .Fmt(FmtM), .OpCtrl(OpM), .XZero, .YZero, .XInf, .YInf, .ZInf(1'b0),
    .XNaN, .YNaN, .ZNaN(1'b0), .XSNaN, .YSNaN, .ZSNaN(1'b0), .PostProcSel(PpM), .FmaAs(1'b0), .FmaPs(1'b0), .FmaSs(1'b0), .FmaSe('0),
    .FmaSm('0), .FmaASticky(1'b0), .FmaSCnt('0), .DivSticky(sticky), .DivUe(Ue), .DivUm(Um), .CvtCs(1'b0), .CvtCe('0),
    .CvtResSubnormUf(1'b0), .CvtShiftAmt('0), .ToInt(1'b0), .Zfa(1'b0), .CvtLzcIn('0), .IntZero(1'b0),
    .PostProcRes(ppr), .PostProcFlg(ppf), .FCvtIntRes());
  always_ff @(posedge clk) begin
    if (rst || kill) begin s1 <= 0; s2 <= 0; m <= 0; done <= 0; busy <= 0; end
    else begin
      s1 <= start; s2 <= s1; m <= FDone; done <= m;
      if (start) busy <= 1; else if (done) busy <= 0;
    end
    if (start) begin ih <= instr; ah <= a; bh <= b; end
    if (m) begin y <= ppr; fl <= ppf; end
  end
endmodule
