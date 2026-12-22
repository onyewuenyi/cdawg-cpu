// fp_arith_pipe.sv - floating-point arithmetic pipe, built from Wally's FPU datapath units
// Fully pipelined, 4 cycles: add, multiply, fused multiply-add, compare, classify, sign injection, conversion and move.
// Everything except divide and square root, which are in fp_divsqrt_pipe.
// Wally's fctrl decodes the instruction one cycle before the operands arrive.
// v follows an operation down the pipe.  With GATE set, the wide data registers are clocked and the first stage sees its operands only
// for a real operation, and y and fl are valid only while yv is set.  fctrl's own control registers are always clocked.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module fp_arith_pipe import cvw::*; #(parameter bit GATE = ooo_pkg::GATE_FP_ARITH) (
  input  logic        clk, rst,
  input  logic        v,              // an operation is in the operand-read stage
  input  logic [2:0]  frm,
  input  logic [31:0] instr,          // operand-read stage
  input  logic [63:0] a, b, c,        // first execute stage; a may be an integer source
  output logic [63:0] y,              // fourth execute stage
  output logic [4:0]  fl,
  output logic        yv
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

  logic        v1, v2, v3;            // operation in the first, second and third execute stage
  always_ff @(posedge clk) begin v1 <= v && !rst; v2 <= v1 && !rst; v3 <= v2 && !rst; yv <= v3 && !rst; end
  logic [63:0] ai, bi, ci;
  operand_isolate #(.W(192), .EN(GATE)) iso(.en(v1), .d({a, b, c}), .q({ai, bi, ci}));

  // add and subtract are a*1+b; multiply is a*b+0
  logic [63:0] one, zero, x, yy, z;
  wire         isfma = PpE == POSTPROC_FMA;
  always_comb begin
    one  = FmtE == 2'd1 ? 64'h3ff0_0000_0000_0000 : FmtE == 2'd0 ? 64'hffff_ffff_3f80_0000 : 64'hffff_ffff_ffff_3c00;
    zero = FmtE == 2'd1 ? 64'h0 : FmtE == 2'd0 ? 64'hffff_ffff_0000_0000 : 64'hffff_ffff_ffff_0000;
    x  = ai;
    yy = (isfma && OpE[2] && OpE[1]) ? one : bi;
    z  = !OpE[2] ? ci : OpE[1] ? bi : zero;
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
  fcvt #(P) fcvt(.Xs, .Xe, .Xm, .Int(ai), .OpCtrl(OpE), .ToInt(WIntE), .XZero, .Fmt(FmtE), .Ce(e.Ce), .ShiftAmt(e.ShAmt),
    .ResSubnormUf(e.SubUf), .Cs(e.Cs), .IntZero(e.IntZero), .LzcIn(e.LzcIn));

  logic [63:0] cmpf, cmpi, sgn, cls, rnd, imm, mvi, mvx;
  logic        cmpnv, rnv, rnx;
  logic [4:0]  rs1E;
  logic [1:0]  fmt2E;
  always_ff @(posedge clk) begin rs1E <= instr[19:15]; fmt2E <= instr[26:25]; end       // too few for a clock gate
  fcmp #(P) fcmp(.Fmt(FmtE), .OpCtrl(OpE), .Zfa(ZfaE), .Xs, .Ys, .Xe, .Ye, .Xm, .Ym, .XZero, .YZero, .XNaN, .YNaN, .XSNaN, .YSNaN,
    .X(x), .Y(yy), .CmpNV(cmpnv), .CmpFpRes(cmpf), .CmpIntRes(cmpi));
  fsgninj #(P) fsgn(.Xs, .Ys, .X(XBox), .Fmt(FmtE), .OpCtrl(OpE[1:0]), .SgnRes(sgn));
  fclassify #(P) fclass(.Xs, .XNaN, .XSNaN, .XSubnorm(XSub), .XZero, .XInf, .ClassRes(cls));
  fround #(P) fround(.Xs, .Xe, .Xm, .XNaN, .XSNaN, .Fmt(FmtE), .Frm(FrmE), .Nf, .ZfaFRoundNX(NXopE), .FRound(rnd), .FRoundNV(rnv), .FRoundNX(rnx));
  fli #(P) fli(.Rs1(rs1E), .Fmt(fmt2E), .Imm(imm));
  wire isrnd = OpE == 3'b100 && ZfaE;
  always_comb begin
    mvi = FmtE == 2'd1 ? ai : FmtE == 2'd0 ? {32'hffff_ffff, ai[31:0]} : {48'hffff_ffff_ffff, ai[15:0]};
    mvx = FmtE == 2'd1 ? ai : FmtE == 2'd0 ? {{32{ai[31]}}, ai[31:0]} : {{48{ai[15]}}, ai[15:0]};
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
  gated_regs #(.T(em_t), .GATE(GATE)) m_regs(.clk, .en(v1), .d(e), .q(m));
  always_ff @(posedge clk) CvtIntM <= CvtIntE;

  logic [63:0] ppr, cvi, y3;
  logic [4:0]  ppf, f3;
  postprocess #(P) post(.Xs(m.Xs), .Ys(m.Ys), .Xm(m.Xm), .Ym(m.Ym), .Zm(m.Zm), .Frm(FrmM), .Fmt(FmtM), .OpCtrl(OpM), .XZero(m.XZero),
    .YZero(m.YZero), .XInf(m.XInf), .YInf(m.YInf), .ZInf(m.ZInf), .XNaN(m.XNaN), .YNaN(m.YNaN), .ZNaN(m.ZNaN), .XSNaN(m.XSNaN),
    .YSNaN(m.YSNaN), .ZSNaN(m.ZSNaN), .PostProcSel(PpM), .FmaAs(m.As), .FmaPs(m.Ps), .FmaSs(m.Ss), .FmaSe(m.Se), .FmaSm(m.Sm),
    .FmaASticky(m.ASticky), .FmaSCnt(m.SCnt), .DivSticky(1'b0), .DivUe('0), .DivUm('0), .CvtCs(m.Cs), .CvtCe(m.Ce),
    .CvtResSubnormUf(m.SubUf), .CvtShiftAmt(m.ShAmt), .ToInt(WIntM), .Zfa(ZfaM), .CvtLzcIn(m.LzcIn), .IntZero(m.IntZero),
    .PostProcRes(ppr), .PostProcFlg(ppf), .FCvtIntRes(cvi));
  // two more registers give synthesis room to spread the adder and rounder over the pipe
  wire [63:0] y2 = CvtIntM ? cvi : WIntM ? m.ires : ResM[0] ? ppr : m.fres;
  wire [4:0]  f2 = ResM == 2'b01 ? ppf : {m.nv, 3'b0, m.nx};
  gated_regs #(.T(logic [68:0]), .GATE(GATE)) y3_regs(.clk, .en(v2), .d({y2, f2}), .q({y3, f3}));
  gated_regs #(.T(logic [68:0]), .GATE(GATE)) y_regs(.clk, .en(v3), .d({y3, f3}), .q({y, fl}));
endmodule
