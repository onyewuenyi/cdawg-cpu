// fpunit.sv - floating-point pipes built from Wally's FPU datapath units
//   fpipe:    fully pipelined, 4 cycles, every operation except divide and square root
//   fdivpipe: iterative divide and square root, one at a time
// Wally's fctrl decodes the instruction one cycle before the operands arrive.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module fpipe import cvw::*; (
  input  logic        clk, rst,
  input  logic [2:0]  frm,
  input  logic [31:0] instr,          // operand-read stage
  input  logic [63:0] a, b, c,        // first execute stage; a may be an integer source
  output logic [63:0] y,              // fourth execute stage
  output logic [4:0]  fl
);
  `include "config.vh"
  `include "parameter-defs.vh"
  logic [2:0]  FrmE, FrmM, OpE, OpM;
  logic [1:0]  FmtE, FmtM, ResE, ResM, PpE, PpM;
  logic        ZfaE, ZfaM, NXopE, WIntE, WIntM, CvtIntE, CvtIntM, ActE, XEn, YEn, ZEn;
  fctrl #(P) ctl(.clk, .reset(rst), .StallE(1'b0), .StallM(1'b0), .StallW(1'b0), .FlushE(1'b0), .FlushM(1'b0), .FlushW(1'b0),
    .IntDivE(1'b0), .FRM_REGW(frm), .STATUS_FS(2'b11), .FDivBusyE(1'b0), .InstrD(instr), .Funct7D(instr[31:25]), .OpD(instr[6:0]),
    .Rs2D(instr[24:20]), .Funct3D(instr[14:12]), .XEnD(), .YEnD(), .ZEnD(), .XEnE(XEn), .YEnE(YEn), .ZEnE(ZEn), .FCvtIntE(CvtIntE),
    .FCvtIntW(), .FrmE, .FrmM, .FmtE, .FmtM, .OpCtrlE(OpE), .OpCtrlM(OpM), .FpLoadStoreM(), .PostProcSelE(PpE), .PostProcSelM(PpM),
    .FResSelE(ResE), .FResSelM(ResM), .FResSelW(), .FPUActiveE(ActE), .ZfaE, .ZfaM, .ZfaFRoundNXE(NXopE), .FRegWriteE(), .FRegWriteM(),
    .FRegWriteW(), .FWriteIntE(WIntE), .FWriteIntM(WIntM), .Adr1D(), .Adr2D(), .Adr3D(), .Adr1E(), .Adr2E(), .Adr3E(),
    .IllegalFPUInstrD(), .FDivStartE(), .IDivStartE());

  // add and subtract are a*1+b; multiply is a*b+0
  logic [63:0] one, zero, x, yy, z;
  wire         isfma = PpE == POSTPROC_FMA;
  always_comb begin
    one  = FmtE == 2'd1 ? 64'h3ff0_0000_0000_0000 : FmtE == 2'd0 ? 64'hffff_ffff_3f80_0000 : 64'hffff_ffff_ffff_3c00;
    zero = FmtE == 2'd1 ? 64'h0 : FmtE == 2'd0 ? 64'hffff_ffff_0000_0000 : 64'hffff_ffff_ffff_0000;
    x  = a;
    yy = (isfma && OpE[2] && OpE[1]) ? one : b;
    z  = !OpE[2] ? c : OpE[1] ? b : zero;
  end

  logic                Xs, Ys, Zs, XNaN, YNaN, ZNaN, XSNaN, YSNaN, ZSNaN, XSub, XZero, YZero, ZZero, XInf, YInf, ZInf, XMax;
  logic [P.NE-1:0]     Xe, Ye, Ze;
  logic [P.NF:0]       Xm, Ym, Zm;
  logic [P.FLEN-1:0]   XBox;
  logic [P.NE-2:0]     Bias;
  logic [P.LOGFLEN-1:0] Nf;
  unpack #(P) unpack(.X(x), .Y(yy), .Z(z), .Fmt(FmtE), .XEn, .YEn, .ZEn, .FPUActive(ActE), .Xs, .Ys, .Zs, .Xe, .Ye, .Ze, .Xm, .Ym, .Zm,
    .XNaN, .YNaN, .ZNaN, .XSNaN, .YSNaN, .ZSNaN, .XSubnorm(XSub), .XZero, .YZero, .ZZero, .XInf, .YInf, .ZInf, .XExpMax(XMax),
    .XPostBox(XBox), .Bias, .Nf);

  typedef struct packed {
    logic                          Xs, Ys, XZero, YZero, XInf, YInf, ZInf, XNaN, YNaN, ZNaN, XSNaN, YSNaN, ZSNaN;
    logic [P.NF:0]                 Xm, Ym, Zm;
    logic                          ASticky, InvA, As, Ps, Ss;
    logic [P.FMALEN-1:0]           Sm;
    logic [P.NE+1:0]               Se;
    logic [$clog2(P.FMALEN+1)-1:0] SCnt;
    logic [P.NE:0]                 Ce;
    logic [P.LOGCVTLEN-1:0]        ShAmt;
    logic                          SubUf, Cs, IntZero;
    logic [P.CVTLEN-1:0]           LzcIn;
    logic [63:0]                   fres, ires;
    logic                          nv, nx;
  } em_t;
  em_t e, m;
  assign {e.Xs, e.Ys, e.XZero, e.YZero, e.XInf, e.YInf, e.ZInf, e.XNaN, e.YNaN, e.ZNaN, e.XSNaN, e.YSNaN, e.ZSNaN} =
         {Xs, Ys, XZero, YZero, XInf, YInf, ZInf, XNaN, YNaN, ZNaN, XSNaN, YSNaN, ZSNaN};
  assign {e.Xm, e.Ym, e.Zm} = {Xm, Ym, Zm};
  fma #(P) fma(.Xs, .Ys, .Zs, .Xe, .Ye, .Ze, .Xm, .Ym, .Zm, .XZero, .YZero, .ZZero, .OpCtrl(OpE), .ASticky(e.ASticky), .Sm(e.Sm),
    .InvA(e.InvA), .As(e.As), .Ps(e.Ps), .Ss(e.Ss), .Se(e.Se), .SCnt(e.SCnt));
  fcvt #(P) fcvt(.Xs, .Xe, .Xm, .Int(a), .OpCtrl(OpE), .ToInt(WIntE), .XZero, .Fmt(FmtE), .Ce(e.Ce), .ShiftAmt(e.ShAmt),
    .ResSubnormUf(e.SubUf), .Cs(e.Cs), .IntZero(e.IntZero), .LzcIn(e.LzcIn));

  logic [63:0] cmpf, cmpi, sgn, cls, rnd, imm, mvi, mvx;
  logic        cmpnv, rnv, rnx;
  logic [4:0]  rs1E;
  logic [1:0]  fmt2E;
  always_ff @(posedge clk) begin rs1E <= instr[19:15]; fmt2E <= instr[26:25]; end
  fcmp #(P) fcmp(.Fmt(FmtE), .OpCtrl(OpE), .Zfa(ZfaE), .Xs, .Ys, .Xe, .Ye, .Xm, .Ym, .XZero, .YZero, .XNaN, .YNaN, .XSNaN, .YSNaN,
    .X(x), .Y(yy), .CmpNV(cmpnv), .CmpFpRes(cmpf), .CmpIntRes(cmpi));
  fsgninj #(P) fsgn(.Xs, .Ys, .X(XBox), .Fmt(FmtE), .OpCtrl(OpE[1:0]), .SgnRes(sgn));
  fclassify #(P) fclass(.Xs, .XNaN, .XSNaN, .XSubnorm(XSub), .XZero, .XInf, .ClassRes(cls));
  fround #(P) fround(.Xs, .Xe, .Xm, .XNaN, .XSNaN, .Fmt(FmtE), .Frm(FrmE), .Nf, .ZfaFRoundNX(NXopE), .FRound(rnd), .FRoundNV(rnv), .FRoundNX(rnx));
  fli #(P) fli(.Rs1(rs1E), .Fmt(fmt2E), .Imm(imm));
  wire isrnd = OpE == 3'b100 && ZfaE;
  always_comb begin
    mvi = FmtE == 2'd1 ? a : FmtE == 2'd0 ? {32'hffff_ffff, a[31:0]} : {48'hffff_ffff_ffff, a[15:0]};
    mvx = FmtE == 2'd1 ? a : FmtE == 2'd0 ? {{32{a[31]}}, a[31:0]} : {{48{a[15]}}, a[15:0]};
    case ({OpE[2], &OpE[1:0] | isrnd})
      2'b00:   e.fres = sgn;
      2'b01:   e.fres = mvi;
      2'b10:   e.fres = cmpf;
      default: e.fres = OpE[0] ? imm : rnd;
    endcase
    e.ires = ResE == 2'b10 ? cls : ResE == 2'b11 ? mvx : cmpi;
    e.nv = cmpnv && (OpE[2] || WIntE) && !isrnd || rnv && isrnd;
    e.nx = rnx && isrnd;
  end
  always_ff @(posedge clk) begin m <= e; CvtIntM <= CvtIntE; end

  logic [63:0] ppr, cvi, y3;
  logic [4:0]  ppf, f3;
  postprocess #(P) post(.Xs(m.Xs), .Ys(m.Ys), .Xm(m.Xm), .Ym(m.Ym), .Zm(m.Zm), .Frm(FrmM), .Fmt(FmtM), .OpCtrl(OpM), .XZero(m.XZero),
    .YZero(m.YZero), .XInf(m.XInf), .YInf(m.YInf), .ZInf(m.ZInf), .XNaN(m.XNaN), .YNaN(m.YNaN), .ZNaN(m.ZNaN), .XSNaN(m.XSNaN),
    .YSNaN(m.YSNaN), .ZSNaN(m.ZSNaN), .PostProcSel(PpM), .FmaAs(m.As), .FmaPs(m.Ps), .FmaSs(m.Ss), .FmaSe(m.Se), .FmaSm(m.Sm),
    .FmaASticky(m.ASticky), .FmaSCnt(m.SCnt), .DivSticky(1'b0), .DivUe('0), .DivUm('0), .CvtCs(m.Cs), .CvtCe(m.Ce),
    .CvtResSubnormUf(m.SubUf), .CvtShiftAmt(m.ShAmt), .ToInt(WIntM), .Zfa(ZfaM), .CvtLzcIn(m.LzcIn), .IntZero(m.IntZero),
    .PostProcRes(ppr), .PostProcFlg(ppf), .FCvtIntRes(cvi));
  // two more registers give synthesis room to spread the adder and rounder over the pipe
  always_ff @(posedge clk) begin
    y3 <= CvtIntM ? cvi : WIntM ? m.ires : ResM[0] ? ppr : m.fres;
    f3 <= ResM == 2'b01 ? ppf : {m.nv, 3'b0, m.nx};
    y <= y3; fl <= f3;
  end
endmodule

module fdivpipe import cvw::*; (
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

// legality check for the decoder, so that one table defines the instruction set
module fpillegal import cvw::*; (input logic [31:0] i, input logic [1:0] fs, input logic [2:0] frm, output logic ill);
  `include "config.vh"
  `include "parameter-defs.vh"
  fctrl #(P) ctl(.clk(1'b0), .reset(1'b0), .StallE(1'b0), .StallM(1'b0), .StallW(1'b0), .FlushE(1'b0), .FlushM(1'b0), .FlushW(1'b0),
    .IntDivE(1'b0), .FRM_REGW(frm), .STATUS_FS(fs), .FDivBusyE(1'b0), .InstrD(i), .Funct7D(i[31:25]), .OpD(i[6:0]), .Rs2D(i[24:20]),
    .Funct3D(i[14:12]), .XEnD(), .YEnD(), .ZEnD(), .XEnE(), .YEnE(), .ZEnE(), .FCvtIntE(), .FCvtIntW(), .FrmE(), .FrmM(), .FmtE(), .FmtM(),
    .OpCtrlE(), .OpCtrlM(), .FpLoadStoreM(), .PostProcSelE(), .PostProcSelM(), .FResSelE(), .FResSelM(), .FResSelW(), .FPUActiveE(),
    .ZfaE(), .ZfaM(), .ZfaFRoundNXE(), .FRegWriteE(), .FRegWriteM(), .FRegWriteW(), .FWriteIntE(), .FWriteIntM(), .Adr1D(), .Adr2D(),
    .Adr3D(), .Adr1E(), .Adr2E(), .Adr3E(), .IllegalFPUInstrD(ill), .FDivStartE(), .IDivStartE());
endmodule
