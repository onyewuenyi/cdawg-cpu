// vpipe.sv - one 128-bit vector pipe
//   RR operand read | V1 | V2 simple results | V3 | V4 multiply, reduction, crypto and floating-point results
// Values are computed first, then merged with the old destination under the mask and vector length.
// With GATE set, the data registers of a stage are clocked only when the stage before it holds an operation, and those of V3 and
// V4 only for an operation of four cycles.  Each pipe has its own valid bits, so a pipe without work is not clocked whatever the
// other does.  Nothing may read a stage whose valid bit is clear.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

module vpipe import ooo_pkg::*; import vpipe_pkg::*; #(parameter bit FP = 0, MU = 0, MX = 0, GATE = GATE_VPIPE) (   // MU: multiply; MX: reductions, permutations, crypto
  input  logic         clk, rst,
  input  logic [2:0]   frm,
  // operand read
  input  logic         v,
  input  uop_t         u,
  input  vreg_t        s1, s2, od, v0,       // vs1, vs2, old vd, mask
  input  xlen_t        x,                    // scalar operand
  input  logic [7:0]   vl,
  input  logic         lo_v,                 // V1: the old destination of a multiply-add that adds to it arrives only now
  input  vreg_t        lo,
  input  logic         ld_v,                 // V2: or only now, straight from the pipe that makes it
  input  vreg_t        ld,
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
  // The data of a stage is one group of registers.  What says that a stage holds something, and of what kind, is control: the
  // valid bits and k1 to k4, clocked always.  Of the instruction, V1 keeps only what it or a later stage reads.
  typedef struct packed {
    logic [5:0]   f6;                        // function field
    logic [4:0]   vs1;
    logic [2:0]   vk;
    logic         vm;                        // unmasked
    vctl_t        c;
    vreg_t        a, b, d, m;
    logic [127:0] ml;
    xlen_t        im;
    logic [7:0]   vmx;
    logic [4:0]   aop;
    logic [2:0]   pop;
    logic [1:0]   xe, xk;                    // xk: scalar result: 0 element 0, 1 count, 2 first
    logic         hi, sa, sb, sub, add, mfrm, dot, xf;
  } s1_t;
  typedef struct packed {vctl_t c; logic [7:0] vl; vreg_t d, m, r, mr; xlen_t xr;} s2_t;
  typedef struct packed {vctl_t c; logic [7:0] vl; vreg_t d, m;} s3_t;                      // what an operation of four cycles takes along
  typedef struct packed {s3_t s3, s4;} s34_t;
  // control: kind of operation, element width, vl, what decides bnc (nw: a destination without an old value), four cycles, an integer
  // multiply-add whose sum is made in V2 (ms), and whether it subtracts (su)
  typedef struct packed {logic [5:0] op; logic [1:0] e; logic [7:0] vl; logic vc, mul, red, nw, all, lg, ms, su;} k1_t;
  typedef struct packed {logic isf, isc, red, lg, ms, su; logic [1:0] e;} k2_t;
  s1_t          n1, q1;
  s2_t          n2, q2;
  s34_t         n34, q34;
  k1_t          k1;
  k2_t          k2, k3, k4;
  logic         v1, v2, v3, v4;
  vreg_t        dty, fy, vcy, f_m, r4;
  always_ff @(posedge clk) begin
    v1 <= v && !rst; v2 <= v1; v3 <= v2; v4 <= v3;
    k1 <= '{u.op, we, vl, isvc, u.op == 6'(VO_MUL), red, u.vnold && u.rdv && u.pd[PRL], rc.all, vlong(u), vlate(u) && u.op == 6'(VO_MUL), f6 == 6'h2f};
    k2 <= '{k1.op == 6'(VO_FP), k1.op == 6'(VO_VC), k1.red, k1.lg, k1.ms, k1.su, k1.e}; k3 <= k2; k4 <= k3;
  end
  wire          l1 = v1 && k1.lg, l2 = v2 && k2.lg, l3 = v3 && k3.lg, l4 = v4 && k4.lg;      // an operation of four cycles is in V1 to V4
  always_comb begin
    n1 = '0;
    n1.f6 = i[31:26]; n1.vs1 = i[19:15]; n1.vk = u.vk; n1.vm = i[25];
    n1.c = rc; n1.aop = rop; n1.a = ra; n1.b = rb; n1.d = od; n1.m = v0; n1.im = immv; n1.vmx = vlmax;
    n1.pop = gath ? 3'(!vv) : slup ? 3'd2 : sldn ? 3'd3 : sl1u ? 3'd4 : 3'd5;
    // multiply: products of vs1 and vs2, or of vs1 and vd; those are added to vs2 here, the others to vd in V2
    n1.hi = opm && f6 inside {6'h24, 6'h26, 6'h27}; n1.sa = f6 != 6'h24; n1.sb = f6 == 6'h27;
    n1.sub = f6 == 6'h2b; n1.add = f6 == 6'h29; n1.mfrm = f6 inside {6'h29, 6'h2b};
    n1.dot = dot4; if (dot4) begin n1.sa = f6[2] ^ f6[1]; n1.sb = f6[2]; end
    n1.xe = sew[1:0]; n1.xk = cpop ? 2'd1 : first ? 2'd2 : 2'd0; n1.xf = opf;
    for (int k = 0; k < 128; k++) begin      // mask logic
      logic p, q, r; p = s2[k]; q = s1[k];
      case (f6[2:0]) 0: r = p & ~q; 1: r = p & q; 2: r = p | q; 3: r = p ^ q; 4: r = p | ~q; 5: r = ~(p & q); 6: r = ~(p | q); default: r = ~(p ^ q); endcase
      n1.ml[k] = r;
    end
  end
  gated_regs #(.T(s1_t), .GATE(GATE)) s1_regs(.clk, .en(v), .d(n1), .q(q1));
  wire vctl_t   c1 = q1.c;
  wire vreg_t   a1 = q1.a, b1 = q1.b, d1 = q1.d, m1_ = q1.m;
  wire xlen_t   i1 = q1.im;
  wire [127:0]  ml1 = q1.ml;
  wire [7:0]    vl1 = k1.vl, vmx1 = q1.vmx;
  wire [4:0]    op1 = q1.aop;
  wire [2:0]    pop1 = q1.pop;
  wire [1:0]    e1_ = k1.e, xe1 = q1.xe, xk1 = q1.xk;
  wire          hi1 = q1.hi, sa1 = q1.sa, sb1 = q1.sb, sub1 = q1.sub, add1 = q1.add, mfrm1 = q1.mfrm, dot1 = q1.dot, xf1 = q1.xf;
  wire          red1 = k1.red, vc1 = k1.vc, mul1 = k1.mul;
  // nothing may be written when vl is 0, but without the old value there is nothing to keep; crypto needs whole groups
  assign bnc = v1 && ((vl1 == 0 && k1.nw && !k1.all) || (vc1 && vl1[1:0] != 0));

  wire        isalu = v1 && k1.op == 6'(VO_ALU), isprm = v1 && k1.op == 6'(VO_PRM);
  wire [15:0] mk1 = 16'(m1_ >> c1.base[6:0]);
  vreg_t [3:0]       ay, py, ry, my;
  logic  [3:0][15:0] am;
  for (genvar e = 0; e < 4; e++) begin : w
    valu #(.E(e)) al(.en(isalu && e1_ == e), .op(op1), .a(a1), .b(b1), .mk(mk1), .base(c1.base), .y(ay[e]), .m(am[e]));
    if (MX) begin : mx
      logic [15:0] act;
      always_comb for (int k = 0; k < 16; k++) act[k] = (8'(q1.vk) << (4 - e)) + 8'(k) < vl1 && (q1.vm || m1_[7'((8'(q1.vk) << (4 - e)) + 8'(k))]);
      vperm #(.E(e)) pm(.en(isprm && e1_ == e), .op(pop1), .a(a1), .b(b1), .x(i1), .vlmax(vmx1), .vl(vl1), .ren(v1 && red1 && e1_ == e), .rop(q1.f6[2:0]),
        .act, .y(py[e]), .ry(ry[e]));
    end else begin : nomx
      assign py[e] = '0; assign ry[e] = '0;
    end
    if (MU) begin : mu
      vmuls #(.E(e)) mu(.en(v1 && mul1 && e1_ == e), .hi(hi1), .sa(sa1), .sb(sb1), .sub(sub1), .add(add1), .a(mfrm1 ? d1 : a1), .b(b1), .c(a1), .y(my[e]));
    end else begin : nomu
      assign my[e] = '0;
    end
  end

  // ---- V2: narrow, merge, scalar results
  always_comb begin
    vreg_t t;
    n2 = '0;
    n2.c = c1; n2.vl = vl1; n2.d = lo_v ? lo : d1; n2.m = m1_;
    t = isprm ? py[e1_] : ay[e1_];
    if (c1.nar) case (c1.ed)
      0: for (int k = 0; k < 8; k++) begin n2.r[8*k +: 8] = t[16*k +: 8]; n2.r[64 + 8*k +: 8] = t[16*k +: 8]; end
      1: for (int k = 0; k < 4; k++) begin n2.r[16*k +: 16] = t[32*k +: 16]; n2.r[64 + 16*k +: 16] = t[32*k +: 16]; end
      default: for (int k = 0; k < 2; k++) begin n2.r[32*k +: 32] = t[64*k +: 32]; n2.r[64 + 32*k +: 32] = t[64*k +: 32]; end
    endcase else n2.r = t;
    n2.mr = c1.ml ? ml1 : 128'(am[e1_]);
    begin
      logic [7:0] n; logic seen;
      n = 0; seen = 0;
      if (isprm && xk1 != 0)
        for (int k = 0; k < 128; k++) if (8'(k) < vl1 && a1[k] && (q1.vm || m1_[k])) begin
          if (xk1 == 1) n = n + 1; else if (!seen) begin seen = 1; n = 8'(k); end
        end
      case (xk1)
        2'd0: case (xe1)
          0: n2.xr = {{56{a1[7]}}, a1[7:0]};
          1: n2.xr = xf1 ? {48'hffff_ffff_ffff, a1[15:0]} : {{48{a1[15]}}, a1[15:0]};
          2: n2.xr = xf1 ? {32'hffff_ffff, a1[31:0]} : {{32{a1[31]}}, a1[31:0]};
          default: n2.xr = a1[63:0];
        endcase
        2'd1: n2.xr = 64'(n);
        default: n2.xr = seen ? 64'(n) : '1;
      endcase
    end
  end
  gated_regs #(.T(s2_t), .GATE(GATE)) s2_regs(.clk, .en(v1), .d(n2), .q(q2));
  assign xo = q2.xr;
  wire vreg_t   d2 = ld_v ? ld : q2.d;
  vmerge mg2(.en(v2), .c(q2.c), .vl(q2.vl), .v0(q2.m), .old(q2.d), .r(q2.r), .m(q2.mr), .y(y2));

  // ---- V4
  // V3 and V4 hold something only for an operation of four cycles, and share an enable: on while one is in V2 or V3
  always_comb begin n34.s3 = '{q2.c, q2.vl, d2, q2.m}; n34.s4 = q34.s3; end
  gated_regs #(.T(s34_t), .GATE(GATE)) s34_regs(.clk, .en(l2 | l3), .d(n34), .q(q34));
  wire vctl_t   c4 = q34.s4.c;
  wire [7:0]    vl4 = q34.s4.vl;
  wire vreg_t   d4 = q34.s4.d, m4_ = q34.s4.m;
  wire          is_f4 = k4.isf, is_c4 = k4.isc;
  if (MU || MX) begin : lng
    // Results of multiply, reductions and the dot product on their way to V4: computed in V1 and only carried from there, so that
    // synthesis can move these registers into the logic.  One enable for all of them, so that it still can.
    typedef struct packed {vreg_t ry, my, r3, r4;} lr_t;
    lr_t ln, lr;
    vreg_t sm;                               // V2: the product, added to the old destination, which may arrive only now
    always_comb begin
      sm = lr.my;
      if (k2.ms) case (k2.e)
        0: for (int k = 0; k < 16; k++) sm[8*k +: 8] = k2.su ? d2[8*k +: 8] - lr.my[8*k +: 8] : d2[8*k +: 8] + lr.my[8*k +: 8];
        1: for (int k = 0; k < 8; k++) sm[16*k +: 16] = k2.su ? d2[16*k +: 16] - lr.my[16*k +: 16] : d2[16*k +: 16] + lr.my[16*k +: 16];
        2: for (int k = 0; k < 4; k++) sm[32*k +: 32] = k2.su ? d2[32*k +: 32] - lr.my[32*k +: 32] : d2[32*k +: 32] + lr.my[32*k +: 32];
        default: for (int k = 0; k < 2; k++) sm[64*k +: 64] = k2.su ? d2[64*k +: 64] - lr.my[64*k +: 64] : d2[64*k +: 64] + lr.my[64*k +: 64];
      endcase
    end
    always_comb begin ln.ry = ry[e1_]; ln.my = dot1 ? dty : my[e1_]; ln.r3 = k2.red ? lr.ry : sm; ln.r4 = lr.r3; end
    gated_regs #(.T(lr_t), .GATE(GATE)) lr_regs(.clk, .en(l1 | l2 | l3), .d(ln), .q(lr));
    assign r4 = lr.r4;
  end else assign r4 = '0;
  if (MU) begin : dt
    vdot4 dt(.sa(sa1), .sb(sb1), .a(a1), .b(b1), .y(dty));
  end else assign dty = '0;
  if (MX) begin : cr
    logic [127:0] hi_;
    vreg_t        kd, ka, kb;                // its operands, held at zero unless this is a crypto operation
    operand_isolate #(.W(384), .EN(GATE)) vc_iso(.en(v1 && vc1), .d({d1, a1, b1}), .q({kd, ka, kb}));
    vcrypto #(.GATE(GATE), .YW(128)) vc(.clk, .en(v1 && vc1), .f6(q1.f6), .vs1f(q1.vs1), .w64(1'b0), .d(256'(kd)), .a(256'(ka)), .b(256'(kb)), .y({hi_, vcy}));
  end else begin : nocr
    assign vcy = '0;
  end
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
    typedef struct packed {logic lat, sab, sfd, cvi, sg, nbx, clp, odd, neg, nar; logic [1:0] we, sew, de;} fctl_t;
    fctl_t f1, f2, f3, f4;
    always_ff @(posedge clk) begin
      // nbx: the source is one size narrower than its lane; clp: clamp to a small integer; odd: round to odd
      f1 <= '{vlate(u), sab, sfd, fi2c, vs1[0], fcw && fc2f, fc2i && de < 2, fcv && vs1[2:0] == 3'd5, f6 == 6'h1c, shiftn, we, sew[1:0], de};
      f2 <= f1; f3 <= f2; f4 <= f3;
    end
    function automatic xlen_t box(input xlen_t s, input logic [1:0] e); return e == 1 ? {48'hffff_ffff_ffff, s[15:0]} : e == 2 ? {32'hffff_ffff, s[31:0]} : s; endfunction
    logic [LN-1:0][63:0] fr, fq; logic [LN-1:0][4:0] ff, fg;
    for (genvar l = 0; l < LN; l++) begin : ln
      xlen_t A, B, D, fa, fb, fc, DL;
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
        DL = box(pick(d2, f2.we), f2.we);    // the old destination as V2 has it: the addend of a multiply-add that adds to it (lat)
      end
      logic yv;                                // lanes past the last element of this width do nothing
      fp_arith_pipe f(.clk, .rst, .v(v && u.op == 6'(VO_FP) && l < (16 >> we)), .frm, .instr(fi), .a(fa), .b(fb), .c(fc), .lc(f1.lat), .cl(DL), .y(fr[l]), .fl(ff[l]), .yv);
      fp_result: assert property (@(posedge clk) disable iff (rst) v4 && is_f4 && l < (16 >> f4.we) |-> yv);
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
        if (l4 && is_f4 && l < (16 >> f4.we) && e < vl4 && (!c4.um || m4_[e[6:0]])) fl4 |= fg[l];
      end
    end
  end else begin : nofp
    assign fy = '0; assign f_m = '0; assign fl4 = '0;
  end
  vmerge mg4(.en(l4), .c(c4), .vl(vl4), .v0(m4_), .old(d4), .r(is_f4 ? fy : is_c4 ? vcy : r4), .m(f_m), .y(y4));
endmodule
