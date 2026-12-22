// fp_illegal.sv - floating-point legality check for the decoder, using Wally's fctrl so that one table defines the instruction set
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module fp_illegal import cvw::*; (input logic [31:0] i, input logic [1:0] fs, input logic [2:0] frm, output logic ill);
  `include "config.vh"
  `include "parameter-defs.vh"
  fctrl #(P) ctl(.clk(1'b0), .reset(1'b0), .StallE(1'b0), .StallM(1'b0), .StallW(1'b0), .FlushE(1'b0), .FlushM(1'b0), .FlushW(1'b0),
    .IntDivE(1'b0), .FRM_REGW(frm), .STATUS_FS(fs), .FDivBusyE(1'b0), .InstrD(i), .Funct7D(i[31:25]), .OpD(i[6:0]), .Rs2D(i[24:20]),
    .Funct3D(i[14:12]), .XEnD(), .YEnD(), .ZEnD(), .XEnE(), .YEnE(), .ZEnE(), .FCvtIntE(), .FCvtIntW(), .FrmE(), .FrmM(), .FmtE(), .FmtM(),
    .OpCtrlE(), .OpCtrlM(), .FpLoadStoreM(), .PostProcSelE(), .PostProcSelM(), .FResSelE(), .FResSelM(), .FResSelW(), .FPUActiveE(),
    .ZfaE(), .ZfaM(), .ZfaFRoundNXE(), .FRegWriteE(), .FRegWriteM(), .FRegWriteW(), .FWriteIntE(), .FWriteIntM(), .Adr1D(), .Adr2D(),
    .Adr3D(), .Adr1E(), .Adr2E(), .Adr3E(), .IllegalFPUInstrD(ill), .FDivStartE(), .IDivStartE());
endmodule
