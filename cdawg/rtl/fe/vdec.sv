// vdec.sv - decides whether a vector instruction can run in the fast pipes, and how it splits into 128-bit operations
// Anything not listed here, or not legal, goes to the serial unit (vec.sv), which also raises every exception.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vdec import ooo_pkg::*; (
  input  uop_t        u,                     // from the scalar decoder: S_VEC, with its scalar operands
  input  logic [7:0]  vt,                    // vtype before this instruction
  input  logic        vill,
  input  logic        von, fon, slow,        // slow: send everything to the serial unit
  input  logic        don,                   // the draft dot-product instructions are enabled
  input  logic        und,                   // leave agnostic elements undisturbed
  input  logic [2:0]  frm,
  output logic        fast,
  output logic [3:0]  n,                     // operations
  output logic [7:0]  vto,                   // vtype after it
  output uop_t        b,                     // what all operations have in common
  output logic [1:0]  hd, h1, h2,            // log2 operations per register of vd, vs1, vs2
  output logic        d0,                    // vd does not advance (masks, reductions)
  output logic        rd1,                   // reduction: later operations continue from vd
  output logic        isset,
  output logic        k2                     // vs2 is one register for all operations
);
  wire [31:0] i = u.instr;
  wire xlen_t x1 = '0, x2 = '0;
  wire [7:0]  vl = '0;
  wire [6:0]  vstart = '0;
  `include "vfields.svh"
  wire vec    = u.fu == FU_SYS && sysop_t'(u.op[3:0]) == S_VEC;
  wire one    = lm <= 0;                     // at most one register
  wire xd     = mvxs | cpop | first;
  wire shiftn = (opi && f6 inside {6'h2c, 6'h2d}) || fcn;                      // two source registers to one
  wire perm   = (gath | slup | sldn | sl1u | sl1d) && one;
  wire mul    = opm && (f6 inside {[6'h24:6'h27], 6'h29, 6'h2b, 6'h2d, 6'h2f, 6'h38, [6'h3a:6'h3f]}) || dot4;
  wire mac    = dot4 || (opm && f6 inside {6'h29, 6'h2b, 6'h2d, 6'h2f, [6'h3c:6'h3f]}) || (opf && (f6[5:3] == 3'b101 || f6[5:2] == 4'b1111));
  wire isld   = i[6:0] == 7'h07;
  wire fpf    = fpu && !(red | (fun1 && vs1 != 5'h10) | (f6 inside {6'h20, 6'h21}));
  wire alu    = (opi && (f6 inside {6'h00, [6'h01:6'h07], [6'h09:6'h0b], 6'h14, 6'h15, 6'h17, [6'h18:6'h1f], 6'h25, 6'h28, 6'h29, 6'h35}))
              || (opm && f6 inside {[6'h30:6'h37]}) || ext || bb1 || vid || merge || (shiftn && opi) || mvnr || mvsx;
  // later parts must still find their elements and the mask after the first has written vd
  wire redk   = one || !((ov(vd, 4'd1, vs2, grp(lm)) && vd != vs2) || (!vm && vd == 0));     // vd == vs2 is safe: only the first part reads it
  wire redf   = redi && opm && redk, fred = fpu && red && redk;
  wire vc     = isvc && !eg256;
  wire unitf  = ismem && unit && (whole || (nf == 0 && !vlm && !fof));
  logic nold;
  always_comb begin
    b = u; fast = 0; n = 1; vto = vt; hd = 0; h1 = 0; h2 = 0; d0 = 0; rd1 = 0; k2 = 0; nold = 0;
    if (vec && von && !slow) begin
      b.isv = 1; b.vta = vt[6] && !und; b.vma = vt[7] && !und; b.rdv = 1; b.exc = 0;
      b.rs4 = !vm ? 7'd64 : '0; b.rs5 = 7'(AVL);
      if (isset) begin
        if (!nill && i[31:30] != 2'b10) begin
          fast = 1; vto = nt[7:0]; b.fu = FU_ALU; b.op = 6'(A_VSET); n = u.rdv ? 4'd2 : 4'd1; b.rs4 = '0; b.rs5 = '0;
          b.useimm = i[31:30] == 2'b11 || (vs1 == 0 && vd != 0); b.imm = i[31:30] == 2'b11 ? 32'(vs1) : '1;
          if (i[31:30] != 2'b11 && vs1 == 0 && vd == 0) begin                              // keep vl
            b.rs1 = 7'(AVL);
            // with as many elements in a group as before nothing is left to do: vl fits, and the type is known here
            if (!vill && $signed(nt[2:0]) - $signed({1'b0, nt[5:3]}) == $signed(vt[2:0]) - $signed({1'b0, vt[5:3]})) begin b.fu = FU_NONE; b.rdv = 0; end
          end
        end
      end else if (ok && unitf) begin
        fast = 1; n = whole ? 4'(nf) + 4'd1 : grp(mm); if (whole) b.rs5 = '0;
        b.fu = isld ? FU_LD : FU_ST; b.rdv = isld; if (isld) b.rd = 7'd64 + 7'(vd); else b.rs2 = 7'd64 + 7'(vd); nold = whole || (b.vta && (vm || b.vma));
        b.vlst = 1;
      end else if (ok && !ismem && (alu | perm | mul | fpf | fred | redf | vc | (cmp && opi) | mlog | xd | (merge && opi))) begin
        fast = 1; b.fu = FU_V;
        b.op = 6'(vc ? VO_VC : fpf ? VO_FP : fred ? VO_FRED : mul ? VO_MUL : redf ? VO_RED : (perm | xd) ? VO_PRM : VO_ALU);
        n = mvnr ? 4'(vs1[2:0]) + 4'd1 : (mlog | xd | mvsx) ? 4'd1 : (widen | shiftn) ? (lm < 0 ? 4'd1 : 4'd2 << lm[1:0]) : grp(lm);
        d0 = maskd | red; rd1 = red;
        if (widen) begin h1 = 1; h2 = 2'(!w2); end
        if (shiftn) begin hd = 1; h1 = 1; end
        if (ext) h2 = xk;
        if (mvnr) begin b.rs5 = '0; b.mv = 1; end
        if (merge && vm) b.rs2 = '0; else if (!vid && !mvsx) b.rs2 = 7'd64 + 7'(vs2);
        if (vv && !onesrc && !mun && !un0 && !mvnr) b.rs1 = 7'd64 + 7'(vs1);
        if (vc) begin b.rs1 = f6 >= 6'h2c ? 7'd64 + 7'(vs1) : '0; k2 = f6 == 6'h29; end
        nold = maskd ? (n == 1 && b.vta && (vm || mlog || b.vma)) : red ? b.vta : mvnr ? 1'b1 : shiftn ? (lm < 0 && b.vta && (vm || b.vma)) :
               (mac | vc | slup) ? 1'b0 : b.vta && (vm || b.vma || merge);
        if (xd) begin nold = 1; b.rdv = u.rdv; end else b.rd = 7'd64 + 7'(vd);
      end
      b.vnold = nold;
      if (!fast) b = u;
    end
  end
endmodule
