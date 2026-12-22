// vpipe.sv - one 128-bit vector pipe
//   RR operand read | V1 | V2 simple results | V3 | V4 multiply, reduction, crypto and floating-point results
// Values are computed first, then merged with the old destination under the mask and vector length.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// how a result is written: which elements this operation covers and what the others become
package vpipe_pkg;
  typedef struct packed {
    logic [1:0] ed;                          // log2 bytes of a destination element
    logic [7:0] base;                        // first element
    logic       nar, half, frac;             // writes one half of the register; which; fractional group, so the rest is tail
    logic       um, ta, ma, all;             // uses the mask; agnostic; ignores vl and mask
    logic       md, ml, one;                 // destination is a mask; by whole mask register; the instruction's only operation
    logic       e0, up;                      // only element 0; elements below off keep their value
    logic [7:0] off;
  } vctl_t;
endpackage

module vmerge import vpipe_pkg::*; (
  input  logic         en,
  input  vctl_t        c,
  input  logic [7:0]   vl,
  input  logic [127:0] v0, old, r, m,
  output logic [127:0] y
);
  always_comb begin
    y = old;
    if (en && (vl != 0 || c.all)) begin
      if (c.md) begin
        for (int b = 0; b < 128; b++)
          if (c.ml || (8'(b) >= c.base && 8'(b) < c.base + (8'd16 >> c.ed))) begin
            if (8'(b) >= vl) y[b] = c.ta | old[b];
            else if (c.um && !v0[b]) y[b] = c.ma | old[b];
            else y[b] = m[7'(8'(b) - c.base)];
          end else if (c.one) y[b] = c.ta | old[b];
      end else
        for (int b = 0; b < 16; b++) begin
          logic [7:0] e; logic mine;
          e = c.base + 8'((c.nar ? 4'(b) & 4'd7 : 4'(b)) >> c.ed); mine = !c.nar || (b[3] == c.half);
          if (c.all) y[8*b +: 8] = r[8*b +: 8];
          else if (!mine) begin if (c.frac && c.ta) y[8*b +: 8] = '1; end
          else if (e >= vl || (c.e0 && e != 0)) begin if (c.ta) y[8*b +: 8] = '1; end
          else if (c.up && e < c.off) ;
          else if (c.um && !v0[e[6:0]]) begin if (c.ma) y[8*b +: 8] = '1; end
          else y[8*b +: 8] = r[8*b +: 8];
        end
    end
  end
endmodule

// integer operations on all elements of one width
module valu #(parameter int E = 0) (
  input  logic               en,
  input  logic [4:0]         op,
  input  logic [127:0]       a, b,           // vs2; vs1 or scalar
  input  logic [15:0]        mk,             // mask bits of these elements
  input  logic [7:0]         base,
  output logic [127:0]       y,
  output logic [15:0]        m
);
  localparam int W = 8 << E, N = 16 >> E;
  always_comb begin
    y = '0; m = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic [W-1:0] p, q, r; logic signed [W-1:0] ps, qs; logic [E+2:0] sh; logic [7:0] c;
      p = a[k*W +: W]; q = b[k*W +: W]; ps = p; qs = q; sh = q[E+2:0]; r = p; c = '0;
      case (op)
        5'd0:  r = p + q;
        5'd1:  r = p - q;
        5'd2:  r = q - p;
        5'd3:  r = p < q ? p : q;
        5'd4:  r = ps < qs ? p : q;
        5'd5:  r = p < q ? q : p;
        5'd6:  r = ps < qs ? q : p;
        5'd7:  r = p & q;
        5'd8:  r = p | q;
        5'd9:  r = p ^ q;
        5'd10: r = p & ~q;
        5'd11: r = p << sh;
        5'd12: r = p >> sh;
        5'd13: r = ps >>> sh;
        5'd14: r = W'({p, p} >> sh);
        5'd15: r = W'(({p, p} << sh) >> W);
        5'd16: r = mk[k] ? q : p;
        5'd17: r = q;
        5'd18: r = W'(base) + W'(k);
        5'd19: for (int j = 0; j < W; j++) r[j] = p[(j / 8) * 8 + 7 - j % 8];
        5'd20: for (int j = 0; j < W / 8; j++) r[8*j +: 8] = p[W - 8 - 8*j +: 8];
        5'd21: for (int j = 0; j < W; j++) r[j] = p[W - 1 - j];
        5'd22: begin c = 8'(W); for (int j = 0; j < W; j++) if (p[j]) c = 8'(W - 1 - j); r = W'(c); end
        5'd23: begin c = 8'(W); for (int j = W - 1; j >= 0; j--) if (p[j]) c = 8'(j); r = W'(c); end
        5'd24: begin for (int j = 0; j < W; j++) c += 8'(p[j]); r = W'(c); end
        default: ;
      endcase
      y[k*W +: W] = r;
      case (op[2:0])                         // comparisons, numbered as in the instruction
        3'd0: m[k] = p == q;
        3'd1: m[k] = p != q;
        3'd2: m[k] = p < q;
        3'd3: m[k] = ps < qs;
        3'd4: m[k] = p <= q;
        3'd5: m[k] = ps <= qs;
        3'd6: m[k] = p > q;
        default: m[k] = ps > qs;
      endcase
    end
  end
endmodule

// sums of four products of bytes, added to c
module vdot4 (input logic sa, sb, input logic [127:0] a, b, c, output logic [127:0] y);
  always_comb
    for (int k = 0; k < 4; k++) begin
      logic signed [17:0] t; logic signed [19:0] s;
      s = '0;
      for (int j = 0; j < 4; j++) begin
        t = $signed({sa & a[32*k + 8*j + 7], a[32*k + 8*j +: 8]}) * $signed({sb & b[32*k + 8*j + 7], b[32*k + 8*j +: 8]});
        s = s + 20'(t);
      end
      y[32*k +: 32] = c[32*k +: 32] + 32'(s);
    end
endmodule

module vmuls #(parameter int E = 0) (
  input  logic         en,
  input  logic         hi, sa, sb,           // high half; operands signed
  input  logic         sub, add,             // product subtracted from, added to c
  input  logic [127:0] a, b, c,
  output logic [127:0] y
);
  localparam int W = 8 << E, N = 16 >> E;
  always_comb begin
    y = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic signed [2*W+1:0] p; logic signed [W:0] x, z; logic [W-1:0] r;
      x = {sa & a[k*W + W - 1], a[k*W +: W]}; z = {sb & b[k*W + W - 1], b[k*W +: W]}; p = x * z;
      r = hi ? p[W +: W] : p[W-1:0];
      y[k*W +: W] = sub ? c[k*W +: W] - r : add ? c[k*W +: W] + r : r;
    end
  end
endmodule

// slides and gathers within one register, and reductions
module vperm #(parameter int E = 0) (
  input  logic         en,
  input  logic [2:0]   op,                   // 0 gather by vector, 1 gather by scalar, 2 slide up, 3 slide down, 4 up by one, 5 down by one
  input  logic [127:0] a, b,
  input  logic [63:0]  x,
  input  logic [7:0]   vlmax, vl,
  input  logic         ren,
  input  logic [2:0]   rop,
  input  logic [15:0]  act,
  output logic [127:0] y,
  output logic [127:0] ry
);
  localparam int W = 8 << E, N = 16 >> E, L = 4 - E;
  function automatic logic [W-1:0] ele(input logic [127:0] s, input logic [L-1:0] k); return s[k*W +: W]; endfunction
  always_comb begin
    y = '0;
    if (en) for (int k = 0; k < N; k++) begin
      logic [W-1:0] q, r;
      q = b[k*W +: W];
      case (op)
        3'd0: r = 64'(q) < 64'(vlmax) ? ele(a, q[L-1:0]) : '0;
        3'd1: r = x < 64'(vlmax) ? ele(a, x[L-1:0]) : '0;
        3'd2: r = ele(a, L'(k) - x[L-1:0]);
        3'd3: r = x < 64'(vlmax) && x[7:0] + 8'(k) < vlmax ? ele(a, L'(k) + x[L-1:0]) : '0;
        3'd4: r = k == 0 ? x[W-1:0] : ele(a, L'(k) - L'(1));
        default: r = 8'(k) + 8'd1 == vl ? x[W-1:0] : ele(a, L'(k) + L'(1));
      endcase
      y[k*W +: W] = r;
    end
  end
  always_comb begin
    logic [W-1:0] s, q;
    s = b[W-1:0]; ry = '0;
    if (ren) begin
      for (int k = 0; k < N; k++) if (act[k]) begin
        q = a[k*W +: W];
        case (rop)
          3'd0: s = s + q;
          3'd1: s = s & q;
          3'd2: s = s | q;
          3'd3: s = s ^ q;
          3'd4: s = s < q ? s : q;
          3'd5: s = $signed(s) < $signed(q) ? s : q;
          3'd6: s = s < q ? q : s;
          default: s = $signed(s) < $signed(q) ? q : s;
        endcase
      end
      ry[W-1:0] = s;
    end
  end
endmodule

module vpipe import ooo_pkg::*; import vpipe_pkg::*; #(parameter bit FP = 0, MX = 0) (   // MX: multiply, reductions, permutations, crypto
  input  logic         clk, rst,
  input  logic [2:0]   frm,
  // operand read
  input  logic         v,
  input  uop_t         u,
  input  vreg_t        s1, s2, od, v0,       // vs1, vs2, old vd, mask
  input  xlen_t        x,                    // scalar operand
  input  logic [7:0]   vl,
  output logic         bnc,                  // V1: this needs the serial unit after all
  output vreg_t        y2,                   // V2
  output xlen_t        xo,                   // V2, scalar
  output vreg_t        y4,                   // V4
  output logic [4:0]   fl4
);
  // ---- operand read: decode, and put the sources into the operation's element width
  wire [31:0] i = u.instr;
  wire [7:0]  vt = u.vt;
  wire        vill = 0, von = 1, fon = 1, don = 1;
  wire [6:0]  vstart = '0;
  wire xlen_t x1 = '0, x2 = '0;
  xlen_t      xs;
  logic isset;
  `include "vfields.svh"
  wire shiftn = (opi && f6 inside {6'h2c, 6'h2d}) || fcn;       // two source registers to one
  wire xsc    = opf && vx;
  assign xs = !xsc ? x : sew == 1 ? (&x[63:16] ? x : 64'h7e00) : sew == 2 ? (&x[63:32] ? x : 64'h7fc0_0000) : x;
  function automatic vreg_t splat(input xlen_t a, input logic [1:0] e);
    case (e) 0: return {16{a[7:0]}}; 1: return {8{a[15:0]}}; 2: return {4{a[31:0]}}; default: return {2{a}}; endcase
  endfunction
  // elements of width e from part h of the register become elements of width e+1
  function automatic vreg_t wid(input vreg_t s, input logic [1:0] e, input logic h, input logic sg);
    logic [63:0] p;
    p = h ? s[127:64] : s[63:0]; wid = '0;
    case (e)
      0: for (int k = 0; k < 8; k++) wid[16*k +: 16] = {{8{sg & p[8*k+7]}}, p[8*k +: 8]};
      1: for (int k = 0; k < 4; k++) wid[32*k +: 32] = {{16{sg & p[16*k+15]}}, p[16*k +: 16]};
      default: for (int k = 0; k < 2; k++) wid[64*k +: 64] = {{32{sg & p[32*k+31]}}, p[32*k +: 32]};
    endcase
  endfunction
  // the same for floating point: exact, and signalling NaNs stay signalling
  function automatic logic [31:0] h2s(input logic [15:0] x);
    logic [7:0] ex; logic [9:0] f; logic [3:0] lz;
    f = x[9:0]; lz = 0; for (int k = 0; k < 10; k++) if (f[k]) lz = 4'(9 - k);
    if (&x[14:10]) ex = 8'hff; else if (x[14:10] != 0) ex = 8'(x[14:10]) + 8'd112;
    else if (f != 0) begin ex = 8'd112 - 8'(lz); f = f << (lz + 4'd1); end else ex = 0;
    return {x[15], ex, f, 13'b0};
  endfunction
  function automatic logic [63:0] s2d(input logic [31:0] x);
    logic [10:0] ex; logic [22:0] f; logic [4:0] lz;
    f = x[22:0]; lz = 0; for (int k = 0; k < 23; k++) if (f[k]) lz = 5'(22 - k);
    if (&x[30:23]) ex = 11'h7ff; else if (x[30:23] != 0) ex = 11'(x[30:23]) + 11'd896;
    else if (f != 0) begin ex = 11'd896 - 11'(lz); f = f << (lz + 5'd1); end else ex = 0;
    return {x[31], ex, f, 29'b0};
  endfunction
  function automatic vreg_t fwid(input vreg_t s, input logic s32, input logic h);
    logic [63:0] p;
    p = h ? s[127:64] : s[63:0];
    if (s32) for (int k = 0; k < 2; k++) fwid[64*k +: 64] = s2d(p[32*k +: 32]);
    else for (int k = 0; k < 4; k++) fwid[32*k +: 32] = h2s(p[16*k +: 16]);
  endfunction
  // conversions: from floating point to integer, from integer, between floating-point widths
  wire fc2i = fcv && vs1[2:0] inside {3'd0, 3'd1, 3'd6, 3'd7}, fi2c = fcv && vs1[2:0] inside {3'd2, 3'd3}, fc2f = fcv && vs1[2:0] inside {3'd4, 3'd5};
  wire uim = f6 inside {6'h0c, 6'h0e, 6'h0f, 6'h25, 6'h35, [6'h28:6'h2f]};
  wire xlen_t immv = vx ? xs : rot ? 64'({f6[0], vs1}) : uim ? 64'(vs1) : {{59{vs1[4]}}, vs1};
  wire [1:0]  we = 2'(sew + 3'(widen | shiftn));                  // width the elements are computed in
  logic       sg1, sg2;
  vreg_t      ra, rb;
  vctl_t      rc;
  logic [4:0] rop;
  always_comb begin
    // signedness of widened operands
    sg2 = f6[0]; sg1 = f6[0];
    if (wsll | shiftn) begin sg2 = 0; sg1 = 0; end
    if (opm && f6[5:3] == 3'b111) case (f6[2:0])
      3'd2: begin sg2 = 1; sg1 = 0; end      // vwmulsu
      3'd6: begin sg2 = 1; sg1 = 0; end      // vwmaccus
      3'd7: begin sg2 = 0; sg1 = 1; end      // vwmaccsu
      default: ;
    endcase
    rb = vv && !mvxs ? s1 : splat(immv, sew[1:0]);
    ra = s2;
    if (fcv) sg2 = vs1[0];
    if (FP && fpu) begin                     // integers and values about to change format are only spread out
      if (widen) rb = fwid(rb, sew[1], u.vk[0]);
      if (widen && !w2) ra = fi2c | fc2f ? wid(ra, sew[1:0], u.vk[0], sg2) : fwid(ra, sew[1], u.vk[0]);
    end else begin
      if (widen | shiftn) rb = wid(rb, sew[1:0], u.vk[0], sg1);
      if (widen && !w2) ra = wid(ra, sew[1:0], u.vk[0], sg2);
    end
    if (ext) begin
      logic [2:0] kk;
      kk = u.vk;
      if (xk == 3) begin ra = wid(ra, 2'd0, kk[2], vs1[0]); ra = wid(ra, 2'd1, kk[1], vs1[0]); ra = wid(ra, 2'd2, kk[0], vs1[0]); end
      else if (xk == 2) begin ra = wid(ra, 2'(sew - 3'd2), kk[1], vs1[0]); ra = wid(ra, 2'(sew - 3'd1), kk[0], vs1[0]); end
      else ra = wid(ra, 2'(sew - 3'd1), kk[0], vs1[0]);
    end
    rop = 5'd31;
    if (opi) case (f6)
      6'h00: rop = 0; 6'h01: rop = 10; 6'h02: rop = 1; 6'h03: rop = 2; 6'h04: rop = 3; 6'h05: rop = 4; 6'h06: rop = 5; 6'h07: rop = 6;
      6'h09: rop = 7; 6'h0a: rop = 8; 6'h0b: rop = 9; 6'h14: rop = 14; 6'h15: rop = vi ? 14 : 15; 6'h25, 6'h35: rop = 11;
      6'h28, 6'h2c: rop = 12; 6'h29, 6'h2d: rop = 13;
      default: ;
    endcase
    if (cmp) rop = 5'(f6[2:0]);
    if (opm && f6[5:3] == 3'b110) rop = 5'(f6[1]);
    if (merge) rop = vm ? 17 : 16;
    if (mvsx) rop = 17;
    if (vid) rop = 18;
    if (bb1) case (vs1[2:0]) 0: rop = 19; 1: rop = 20; 2: rop = 21; 4: rop = 22; 5: rop = 23; default: rop = 24; endcase
    rc = '0;
    rc.ed = shiftn ? sew[1:0] : we; rc.base = 8'(u.vk) << (3'd4 - 3'(we)); rc.nar = shiftn; rc.half = u.vk[0] && !(lm < 0); rc.frac = lm < 0;
    rc.um = !vm && !merge; rc.ta = u.vta; rc.ma = u.vma; rc.all = mvnr; rc.md = maskd; rc.ml = mlog; rc.one = u.first && u.last;
    rc.e0 = mvsx | red; rc.up = slup; rc.off = |immv[63:8] ? 8'hff : immv[7:0];
    if (rc.e0 | mlog) rc.base = '0;
    if (red | mlog) rc.um = 0;               // the mask selects the elements that take part
    if (isvc) rc.ta = u.vta;
  end

  // ---- V1
  uop_t         u1, u2, u3, u4;
  logic         v1, v2, v3, v4;
  vctl_t        c1, c2, c3, c4;
  vreg_t        a1, b1, d1, m1_, p1, d2, d3, d4, m2_, m3_, m4_;
  xlen_t        i1;
  logic [7:0]   vl1, vl2, vl3, vl4, vmx1;
  logic [4:0]   op1;
  logic [1:0]   e1_, xe1, xe2;
  logic [2:0]   pop1;
  logic         dot1;
  logic         hi1, sa1, sb1, sub1, add1, mfrm1, red1, vc1, mul1, fsx1;
  logic [127:0] ml1;
  logic [1:0]   xk1;                         // scalar result: 0 element 0, 1 count, 2 first
  logic         xf1;
  always_ff @(posedge clk) begin
    v1 <= v && !rst; v2 <= v1; v3 <= v2; v4 <= v3;
    u1 <= u; c1 <= rc; vl1 <= vl; op1 <= rop; e1_ <= we; a1 <= ra; b1 <= rb; d1 <= od; m1_ <= v0; i1 <= immv; vmx1 <= vlmax;
    pop1 <= gath ? 3'(!vv) : slup ? 3'd2 : sldn ? 3'd3 : sl1u ? 3'd4 : 3'd5;
    // multiply: products of vs1 and vs2, or of vs1 and vd
    hi1 <= opm && f6 inside {6'h24, 6'h26, 6'h27}; sa1 <= f6 != 6'h24; sb1 <= f6 == 6'h27;
    sub1 <= f6 inside {6'h2b, 6'h2f}; add1 <= f6 inside {6'h29, 6'h2d, [6'h3c:6'h3f]}; mfrm1 <= f6 inside {6'h29, 6'h2b};
    dot1 <= dot4; if (dot4) begin sa1 <= f6[2] ^ f6[1]; sb1 <= f6[2]; end
    red1 <= red; vc1 <= isvc; mul1 <= u.op == 6'(VO_MUL);
    xe1 <= sew[1:0]; xk1 <= cpop ? 2'd1 : first ? 2'd2 : 2'd0; xf1 <= opf;
    for (int k = 0; k < 128; k++) begin      // mask logic
      logic p, q, r; p = s2[k]; q = s1[k];
      case (f6[2:0]) 0: r = p & ~q; 1: r = p & q; 2: r = p | q; 3: r = p ^ q; 4: r = p | ~q; 5: r = ~(p & q); 6: r = ~(p | q); default: r = ~(p ^ q); endcase
      ml1[k] <= r;
    end
    c2 <= c1; c3 <= c2; c4 <= c3; d2 <= d1; d3 <= d2; d4 <= d3; m2_ <= m1_; m3_ <= m2_; m4_ <= m3_; vl2 <= vl1; vl3 <= vl2; vl4 <= vl3;
    u2 <= u1; u3 <= u2; u4 <= u3;
  end
  // nothing may be written when vl is 0, but without the old value there is nothing to keep; crypto needs whole groups
  assign bnc = v1 && ((vl1 == 0 && u1.vnold && u1.rdv && u1.pd[PRL] && !c1.all) || (vc1 && vl1[1:0] != 0));

  wire        isalu = v1 && u1.op == 6'(VO_ALU), isprm = v1 && u1.op == 6'(VO_PRM);
  wire [15:0] mk1 = 16'(m1_ >> c1.base[6:0]);
  vreg_t [3:0]       ay, py, ry, my;
  logic  [3:0][15:0] am;
  for (genvar e = 0; e < 4; e++) begin : w
    valu #(.E(e)) al(.en(isalu && e1_ == e), .op(op1), .a(a1), .b(b1), .mk(mk1), .base(c1.base), .y(ay[e]), .m(am[e]));
    if (MX) begin : mx
      logic [15:0] act;
      always_comb for (int k = 0; k < 16; k++) act[k] = (8'(u1.vk) << (4 - e)) + 8'(k) < vl1 && (u1.instr[25] || m1_[7'((8'(u1.vk) << (4 - e)) + 8'(k))]);
      vperm #(.E(e)) pm(.en(isprm && e1_ == e), .op(pop1), .a(a1), .b(b1), .x(i1), .vlmax(vmx1), .vl(vl1), .ren(v1 && red1 && e1_ == e), .rop(u1.instr[28:26]),
        .act, .y(py[e]), .ry(ry[e]));
      vmuls #(.E(e)) mu(.en(v1 && mul1 && e1_ == e), .hi(hi1), .sa(sa1), .sb(sb1), .sub(sub1), .add(add1), .a(mfrm1 ? d1 : a1), .b(b1), .c(mfrm1 ? a1 : d1), .y(my[e]));
    end else begin : nomx
      assign py[e] = '0; assign ry[e] = '0; assign my[e] = '0;
    end
  end

  // ---- V2: narrow, merge, scalar results
  vreg_t r2, mr2; xlen_t xr;
  always_ff @(posedge clk) begin
    vreg_t t;
    t = isprm ? py[e1_] : ay[e1_];
    if (c1.nar) case (c1.ed)
      0: for (int k = 0; k < 8; k++) begin r2[8*k +: 8] <= t[16*k +: 8]; r2[64 + 8*k +: 8] <= t[16*k +: 8]; end
      1: for (int k = 0; k < 4; k++) begin r2[16*k +: 16] <= t[32*k +: 16]; r2[64 + 16*k +: 16] <= t[32*k +: 16]; end
      default: for (int k = 0; k < 2; k++) begin r2[32*k +: 32] <= t[64*k +: 32]; r2[64 + 32*k +: 32] <= t[64*k +: 32]; end
    endcase else r2 <= t;
    mr2 <= c1.ml ? ml1 : 128'(am[e1_]);
    begin
      logic [7:0] n; logic seen;
      n = 0; seen = 0;
      if (isprm && xk1 != 0)
        for (int k = 0; k < 128; k++) if (8'(k) < vl1 && a1[k] && (u1.instr[25] || m1_[k])) begin
          if (xk1 == 1) n = n + 1; else if (!seen) begin seen = 1; n = 8'(k); end
        end
      case (xk1)
        2'd0: case (xe1)
          0: xr <= {{56{a1[7]}}, a1[7:0]};
          1: xr <= xf1 ? {48'hffff_ffff_ffff, a1[15:0]} : {{48{a1[15]}}, a1[15:0]};
          2: xr <= xf1 ? {32'hffff_ffff, a1[31:0]} : {{32{a1[31]}}, a1[31:0]};
          default: xr <= a1[63:0];
        endcase
        2'd1: xr <= 64'(n);
        default: xr <= seen ? 64'(n) : '1;
      endcase
    end
  end
  assign xo = xr;
  vmerge mg2(.en(v2), .c(c2), .vl(vl2), .v0(m2_), .old(d2), .r(r2), .m(mr2), .y(y2));

  // ---- V4
  vreg_t dty, r3, r4, fy, vcy, f_m;
  logic  is_f4, is_c4;
  always_ff @(posedge clk) begin r3 <= red1q ? ry2 : my2; r4 <= r3; end
  vreg_t ry2, my2; logic red1q;
  always_ff @(posedge clk) begin ry2 <= ry[e1_]; my2 <= dot1 ? dty : my[e1_]; red1q <= red1; end
  if (MX) begin : cr
    vdot4 dt(.sa(sa1), .sb(sb1), .a(a1), .b(b1), .c(d1), .y(dty));
    logic [127:0] hi_;
    vcrypto vc(.clk, .f6(u1.instr[31:26]), .vs1f(u1.instr[19:15]), .w64(1'b0), .d(256'(d1)), .a(256'(a1)), .b(256'(b1)), .y({hi_, vcy}));
  end else begin : nocr
    assign vcy = '0; assign dty = '0;
  end
  assign is_f4 = u4.op == 6'(VO_FP); assign is_c4 = u4.op == 6'(VO_VC);
  if (FP) begin : fpg
    // the scalar instruction that does the same to one element, in the width the elements are computed in
    function automatic logic [1:0] ffmt(input logic [1:0] e); return e == 1 ? 2'b10 : e == 2 ? 2'b00 : 2'b01; endfunction
    localparam int LN = 8;                   // lanes: 8 of 16 bits, 4 of 32 or 2 of 64
    logic [31:0] fi; logic sab, sfd;
    wire [1:0]   de = shiftn ? sew[1:0] : we;                                     // destination width
    always_comb begin
      sab = 0; sfd = 0;
      fi = {5'b00000, ffmt(we), 10'b0, 3'd7, 5'b0, 7'h53};                        // add, also widening
      casez (f6)
        6'b00_0010, 6'b11_0010, 6'b11_0110: fi[31:27] = 5'b00001;
        6'b10_0111: begin fi[31:27] = 5'b00001; sab = 1; end
        6'b00_0100, 6'b00_0110: begin fi[31:27] = 5'b00101; fi[14:12] = {2'b0, f6[1]}; end
        6'b00_1000, 6'b00_1001, 6'b00_1010: begin fi[31:27] = 5'b00100; fi[14:12] = {1'b0, f6[1:0]}; end
        6'b01_1000, 6'b01_1100: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd2; end
        6'b01_1001: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd0; end
        6'b01_1011: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd1; end
        6'b01_1101: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd1; sab = 1; end
        6'b01_1111: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd0; sab = 1; end
        6'b10_0100, 6'b11_1000: fi[31:27] = 5'b00010;
        6'b10_1???, 6'b11_11??: begin fi[6:0] = {3'b100, f6[0], f6[1] ^ f6[0], 2'b11}; sab = 1; sfd = !f6[2]; end
        6'b01_0011: begin fi[31:27] = 5'b11100; fi[14:12] = 3'd1; end
        6'b01_0010:                          // integers narrower than 32 bits go through 64
          if (fc2i) fi = {5'b11000, ffmt(we), 3'b0, de != 2, !vs1[0], 5'b0, vs1[2] ? 3'd1 : 3'd7, 5'b0, 7'h53};
          else if (fi2c) fi = {5'b11010, ffmt(de), 3'b0, 1'b1, !vs1[0], 5'b0, 3'd7, 5'b0, 7'h53};
          else fi = {5'b01000, ffmt(de), 3'b0, ffmt(fcw ? sew[1:0] : we), 5'b0, vs1[0] ? 3'd1 : 3'd7, 5'b0, 7'h53};
        default: ;
      endcase
    end
    typedef struct packed {logic sab, sfd, cvi, sg, nbx, clp, odd, neg, nar; logic [1:0] we, sew, de;} fctl_t;
    fctl_t f1, f2, f3, f4;
    always_ff @(posedge clk) begin
      // nbx: the source is one size narrower than its lane; clp: clamp to a small integer; odd: round to odd
      f1 <= '{sab, sfd, fi2c, vs1[0], fcw && fc2f, fc2i && de < 2, fcv && vs1[2:0] == 3'd5, f6 == 6'h1c, shiftn, we, sew[1:0], de};
      f2 <= f1; f3 <= f2; f4 <= f3;
    end
    function automatic xlen_t box(input xlen_t s, input logic [1:0] e); return e == 1 ? {48'hffff_ffff_ffff, s[15:0]} : e == 2 ? {32'hffff_ffff, s[31:0]} : s; endfunction
    logic [LN-1:0][63:0] fr, fq; logic [LN-1:0][4:0] ff, fg;
    for (genvar l = 0; l < LN; l++) begin : ln
      xlen_t A, B, D, fa, fb, fc;
      function automatic xlen_t pick(input vreg_t s, input logic [1:0] e);        // element l
        if (l < 2 && e == 3) return s[64*(l%2) +: 64];
        if (l < 4 && e != 1) return 64'(s[32*(l%4) +: 32]);
        return 64'(s[16*l +: 16]);
      endfunction
      always_comb begin
        A = pick(a1, f1.we); B = box(pick(b1, f1.we), f1.we); D = box(pick(d1, f1.we), f1.we);
        if (!f1.cvi) A = box(A, f1.nbx ? f1.sew : f1.we);
        else if (f1.sg) A = f1.we == 1 ? {{48{A[15]}}, A[15:0]} : f1.we == 2 ? {{32{A[31]}}, A[31:0]} : A;
        fa = f1.sab ? B : A; fb = f1.sab ? A : B; fc = D;
        if (f1.sfd) begin fb = D; fc = A; end
      end
      fpipe f(.clk, .rst, .frm, .instr(fi), .a(fa), .b(fb), .c(fc), .y(fr[l]), .fl(ff[l]));
      always_comb begin
        logic [63:0] y, hi; logic fits;
        y = fr[l]; fg[l] = ff[l]; hi = f4.de == 0 ? 64'h7f : 64'h7fff;
        fits = !f4.sg ? y <= {hi[62:0], 1'b1} : $signed(y) <= $signed(hi) && $signed(y) >= $signed(~hi);
        if (f4.clp && !fits) begin fg[l] = 5'b10000; y = !f4.sg ? '1 : y[63] ? ~hi : hi; end
        if (f4.odd) y[0] = y[0] | ff[l][0];
        fq[l] = y;
      end
    end
    always_comb begin
      fy = '0;
      if (f4.nar) case (f4.de)               // both halves, the merge takes one
        0: for (int l = 0; l < 8; l++) begin fy[8*l +: 8] = fq[l][7:0]; fy[64 + 8*l +: 8] = fq[l][7:0]; end
        1: for (int l = 0; l < 4; l++) begin fy[16*l +: 16] = fq[l][15:0]; fy[64 + 16*l +: 16] = fq[l][15:0]; end
        default: for (int l = 0; l < 2; l++) begin fy[32*l +: 32] = fq[l][31:0]; fy[64 + 32*l +: 32] = fq[l][31:0]; end
      endcase else case (f4.we)
        1: for (int l = 0; l < 8; l++) fy[16*l +: 16] = fq[l][15:0];
        2: for (int l = 0; l < 4; l++) fy[32*l +: 32] = fq[l][31:0];
        default: for (int l = 0; l < 2; l++) fy[64*l +: 64] = fq[l];
      endcase
      f_m = '0; fl4 = '0;
      for (int l = 0; l < LN; l++) begin
        logic [7:0] e;
        e = c4.base + 8'(l); f_m[l] = fr[l][0] ^ f4.neg;
        if (is_f4 && l < (16 >> f4.we) && e < vl4 && (!c4.um || m4_[e[6:0]])) fl4 |= fg[l];
      end
    end
  end else begin : nofp
    assign fy = '0; assign f_m = '0; assign fl4 = '0;
  end
  vmerge mg4(.en(v4), .c(c4), .vl(vl4), .v0(m4_), .old(d4), .r(is_f4 ? fy : is_c4 ? vcy : r4), .m(f_m), .y(y4));
endmodule

// Floating-point reductions, in element order, so the result does not depend on how a vector is split.  Four can be under way:
// they take turns in one adder of four stages, so each adds an element every four cycles.
module vfred import ooo_pkg::*; (
  input  logic        clk, rst,
  input  logic [2:0]  frm,
  input  logic        flush_all,
  input  redir_kill_t kill,
  input  logic        v,                     // operand read; only when there is room
  input  uop_t        u,
  input  vreg_t       s1, s2, od, v0,
  input  logic [7:0]  vl,
  output logic [2:0]  n,                     // how many are under way
  output logic        done,
  output uop_t        du,
  output vreg_t       y,
  output logic [4:0]  fl
);
  // r: the adder knows the operation; f: a result is on its way; z: vl is 0; w: widening; e: log2 bytes of a source element
  typedef struct packed {logic b, r, f, z, w; uop_t u; logic [1:0] e; vreg_t s, d; logic [7:0] act; xlen_t acc; logic [4:0] fl;} ctx_t;
  ctx_t c [4];
  logic [1:0] t;                             // whose operands go in; the next one's operation is decoded and its last result arrives
  wire  [1:0] tn = t + 2'd1;
  always_ff @(posedge clk) t <= rst ? 2'd0 : tn;
  function automatic logic dead(input robid_t r); return flush_all || (kill.valid && younger(r, kill.rob)); endfunction
  function automatic logic [1:0] ffmt(input logic [1:0] e); return e == 1 ? 2'b10 : e == 2 ? 2'b00 : 2'b01; endfunction
  function automatic xlen_t box(input xlen_t x, input logic [1:0] e); return e == 1 ? {48'hffff_ffff_ffff, x[15:0]} : e == 2 ? {32'hffff_ffff, x[31:0]} : x; endfunction
  function automatic xlen_t f2w(input xlen_t x, input logic s32);              // to twice the width, exactly
    logic [10:0] ex; logic [22:0] f; logic [4:0] lz;
    f = s32 ? x[22:0] : {x[9:0], 13'b0}; ex = s32 ? 11'(x[30:23]) : 11'(x[14:10]); lz = 0;
    for (int k = 0; k < 23; k++) if (f[k]) lz = 5'(22 - k);
    if (ex == (s32 ? 11'hff : 11'h1f)) ex = s32 ? 11'h7ff : 11'hff;
    else if (ex != 0) ex = ex + (s32 ? 11'd896 : 11'd112);
    else if (f != 0) begin ex = (s32 ? 11'd896 : 11'd112) - 11'(lz); f = f << (lz + 5'd1); end
    return s32 ? {x[31], ex, f, 29'b0} : {32'hffff_ffff, x[15], ex[7:0], f};
  endfunction
  wire [5:0]  op = c[tn].u.instr[31:26];
  wire        mm = !op[5] && op[2];                                            // minimum or maximum
  wire [1:0]  en = c[tn].e + 2'(c[tn].w), ed = c[t].e + 2'(c[t].w);
  wire [31:0] fi = {mm ? 5'b00101 : 5'b00000, ffmt(en), 10'b0, mm ? {2'b0, op[1]} : 3'd7, 5'b0, 7'h53};
  xlen_t      el, fy; logic [4:0] ff; logic [2:0] k; logic go;
  always_comb begin
    k = '0; for (int j = 7; j >= 0; j--) if (c[t].act[j]) k = 3'(j);
    el = c[t].e == 1 ? 64'(c[t].s[16*k +: 16]) : c[t].e == 2 ? 64'(c[t].s[32*k[1:0] +: 32]) : c[t].s[64*k[0] +: 64];
    go = c[t].b && c[t].r && c[t].act != 0;
    done = c[t].b && c[t].act == 0 && !dead(c[t].u.rob);
    du = c[t].u; fl = c[t].fl;
    y = c[t].u.vta && !c[t].z ? '1 : c[t].d;
    if (!c[t].z) case (ed) 1: y[15:0] = c[t].acc[15:0]; 2: y[31:0] = c[t].acc[31:0]; default: y[63:0] = c[t].acc; endcase
    n = '0; for (int j = 0; j < 4; j++) n += 3'(c[j].b);
  end
  fpipe f(.clk, .rst, .frm, .instr(fi), .a(box(c[t].acc, ed)), .b(c[t].w ? f2w(el, c[t].e[1]) : box(el, c[t].e)), .c('0), .y(fy), .fl(ff));
  always_ff @(posedge clk) begin
    if (c[tn].f) begin c[tn].acc <= fy; c[tn].fl <= c[tn].fl | ff; c[tn].f <= 0; end
    if (c[tn].b) c[tn].r <= 1;
    if (go) begin c[t].act[k] <= 0; c[t].f <= 1; end
    if (done) c[t].b <= 0;
    for (int j = 0; j < 4; j++) if (rst || dead(c[j].u.rob)) begin c[j].b <= 0; c[j].f <= 0; end
    if (v && !rst) begin
      logic [1:0] j, e; ctx_t x;
      j = 0; for (int q = 3; q >= 0; q--) if (!c[q].b) j = 2'(q);
      e = u.vt[4:3]; x = '0; x.b = 1; x.u = u; x.e = e; x.w = u.instr[31:30] == 2'b11; x.s = s2; x.d = od; x.acc = s1[63:0]; x.z = vl == 0;
      for (int q = 0; q < 8; q++) begin
        logic [7:0] g; g = (8'(u.vk) << (3'd4 - 3'(e))) + 8'(q);
        x.act[q] = q < (16 >> e) && g < vl && (u.instr[25] || v0[g[6:0]]);
      end
      c[j] <= x;
    end
  end
endmodule
