// vfields.svh - fields, classes and legality of a vector instruction, included wherever one is looked at.
// The including module declares i, x1, x2, vt, vill, vl, vstart, von, fon, don and frm.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
  localparam bit FULLV = 1;                  // the whole V extension, which adds 64-bit high multiplies to Zve64
  // ---- fields
  wire [5:0] f6 = i[31:26]; wire vm = i[25]; wire [4:0] vs2 = i[24:20], vs1 = i[19:15], vd = i[11:7]; wire [2:0] f3 = i[14:12];
  wire isop = i[6:0] == 7'h57, isst = i[6:0] == 7'h27, isvc = i[6:0] == 7'h77, ismem = !isop && !isvc;
  assign isset = isop && f3 == 3'd7;
  wire opi = isop && f3 inside {3'd0, 3'd3, 3'd4}, opm = isop && f3 inside {3'd2, 3'd6};
  wire opf = isop && f3 inside {3'd1, 3'd5}, fvv = isop && f3 == 3'd1, fvf = isop && f3 == 3'd5;
  wire vv = f3 inside {3'd0, 3'd1, 3'd2}, vx = f3 inside {3'd4, 3'd5, 3'd6}, vi = f3 == 3'd3;
  wire [2:0] sew = vt[5:3];
  wire signed [4:0] lm = 5'($signed(vt[2:0]));

  // ---- vset{i}vl{i}
  xlen_t nt, avl; logic nill; logic [7:0] nmax, nvl;
  function automatic logic [7:0] vmax(input logic [2:0] s, input logic signed [4:0] l);
    logic signed [4:0] k; k = 5'sd4 - 5'(s) + l; return k < 0 ? 8'd0 : 8'd1 << k;
  endfunction
  always_comb begin
    nt = !i[31] ? 64'(i[30:20]) : i[30] ? 64'(i[29:20]) : x2;
    nill = |nt[63:8] || nt[5] || nt[2:0] == 3'd4 || (nt[2] && {1'b0, nt[4:3]} > 3'(nt[1:0]) - 3'd1);
    nmax = vmax(nt[5:3], 5'($signed(nt[2:0])));
    avl = i[31:30] == 2'b11 ? 64'(vs1) : vs1 != 0 ? x1 : vd != 0 ? '1 : 64'(vl);
    nvl = nill ? 8'd0 : avl > 64'(nmax) ? nmax : avl[7:0];
  end

  // ---- memory instruction fields
  wire [2:0] nf = i[31:29]; wire [1:0] mop = i[27:26];
  wire [1:0] mw = i[13:12];                                        // 0, 5, 6, 7 -> 1, 2, 4, 8 bytes
  wire unit = mop == 0, idx = mop[0], strd = mop == 2;
  wire whole = unit && vs2 == 5'd8, vlm = unit && vs2 == 5'd11, fof = unit && vs2 == 5'd16;

  // ---- operation classes
  wire fcv    = fvv && f6 == 6'h12, fcw = fcv && vs1[4:3] == 2'b01, fcn = fcv && vs1[4:3] == 2'b10;   // conversions: widening, narrowing
  wire fun1   = fvv && f6 == 6'h13;                                // square root, estimates, classify
  wire widen  = (opm && f6[5:4] == 2'b11) || (opf && f6[5:4] == 2'b11 && !(fvv && f6 inside {6'h31, 6'h33})) || fcw || (opi && f6 == 6'h35);
  wire w2     = (opm && f6 inside {[6'h34:6'h37]}) || (opf && f6 inside {6'h34, 6'h36}) || fcn;                  // vs2 is already wide
  wire narrow = opi && f6 inside {[6'h2c:6'h2f]};
  wire redi   = (opm && vv && f6[5:3] == 0) || (fvv && f6 inside {6'h01, 6'h03, 6'h05, 6'h07});
  wire redw   = (isop && f3 == 0 && f6 inside {6'h30, 6'h31}) || (fvv && f6 inside {6'h31, 6'h33});
  wire red    = redi | redw;
  wire cmp    = (opi || opf) && f6[5:3] == 3'b011;
  wire cry    = opi && f6 inside {[6'h10:6'h13]};                  // vadc vmadc vsbc vmsbc
  wire cmask  = opi && f6 inside {6'h11, 6'h13};
  wire mlog   = opm && vv && f6[5:3] == 3'b011;
  wire un0    = (opm || opf) && f6 == 6'h10;                                // vmv.x.s vcpop vfirst vmv.s.x
  wire mvxs   = un0 && vv && vs1 == 0, cpop = un0 && vv && vs1 == 5'd16, first = un0 && vv && vs1 == 5'd17, mvsx = un0 && vx;
  wire ext    = opm && vv && f6 == 6'h12 && vs1[4:3] == 0;
  wire bb1    = opm && vv && f6 == 6'h12 && vs1[4:3] == 2'b01;      // bit and byte reversal, counts
  wire rot    = opi && f6 inside {6'h14, 6'h15}, wsll = opi && f6 == 6'h35;
  wire mun    = opm && vv && f6 == 6'h14;
  wire msbf   = mun && vs1 == 5'd1, msof = mun && vs1 == 5'd2, msif = mun && vs1 == 5'd3, iota = mun && vs1 == 5'd16, vid = mun && vs1 == 5'd17;
  wire compr  = opm && vv && f6 == 6'h17;
  wire gath   = opi && f6 == 6'h0c, gei16 = isop && f3 == 0 && f6 == 6'h0e;
  wire slup   = opi && !vv && f6 == 6'h0e, sldn = opi && !vv && f6 == 6'h0f;
  wire sl1u   = (opm || opf) && vx && f6 == 6'h0e, sl1d = (opm || opf) && vx && f6 == 6'h0f;
  wire merge  = (opi || fvf) && f6 == 6'h17;
  wire onesrc = ext | bb1 | fcv | fun1;                                  // vs1 selects the operation
  wire fpu    = opf && !(sl1u | sl1d | merge | un0);               // elements go through the floating-point pipes
  wire mvnr   = isop && vi && f6 == 6'h27;
  wire dot4   = don && opm && f6 inside {6'h28, 6'h2a, 6'h2c, 6'h2e};       // Zvdot4a8i (draft 0.1): vdot4au, vdot4asu, vdot4a, vdot4aus
  wire isdiv  = opm && f6[5:2] == 4'b1000;
  wire maskd  = cmp | cmask | mlog | msbf | msof | msif;           // the destination is a mask
  wire masks  = mlog | msbf | msof | msif | iota | cpop | first;   // vs2 is a mask
  wire [1:0] xk = 2'd0 - vs1[2:1];                                 // vf8 -> 3, vf4 -> 2, vf2 -> 1
  // element sizes, log2 bytes
  wire [2:0] ed = sew + 3'(widen | redw), e2 = ext ? sew - 3'(xk) : sew + 3'(narrow | w2), e1 = gei16 ? 3'd1 : sew + 3'(redw);

  wire eg8 = isvc && f6 inside {6'h20, 6'h2b}, eg256 = eg8 || (isvc && sew == 3);            // element group: 8 elements; 256 bits

  // ---- legality
  function automatic logic [3:0] grp(input logic signed [4:0] m); return m <= 0 ? 4'd1 : 4'd1 << m[1:0]; endfunction
  function automatic logic al(input logic [4:0] r, input logic signed [4:0] m); return m <= 3 && m >= -3 && (r & 5'(grp(m) - 4'd1)) == 0; endfunction
  function automatic logic ov(input logic [4:0] a, input logic [3:0] g, input logic [4:0] b, input logic [3:0] h);
    return 6'(a) < 6'(b) + 6'(h) && 6'(b) < 6'(a) + 6'(g);
  endfunction
  // destination d may overlap source s of another element size only at the low end of s or the high end of d
  function automatic logic badov(input logic [4:0] d, input logic signed [4:0] dm, input logic [2:0] de, input logic isbit,
                                 input logic [4:0] s, input logic signed [4:0] sm, input logic [2:0] se);
    if (!ov(d, grp(dm), s, grp(sm))) return 0;
    if (isbit || de < se) return d != s;
    if (de > se) return !(sm >= 0 && 6'(s) == 6'(d) + 6'(grp(dm)) - 6'(grp(sm)));
    return 0;
  endfunction
  wire [7:0] vlmax = vmax(sew, lm);
  logic ok; logic [7:0] evl;
  logic signed [4:0] md, m2, m1, mm; logic [6:0] tot;
  always_comb begin
    ok = 1; evl = vl;
    md = lm + 5'(widen); m2 = ext ? lm - 5'(xk) : lm + 5'(narrow | w2); m1 = gei16 ? lm + 5'sd1 - 5'(sew) : lm;
    mm = lm + 5'(mw) - 5'(sew); tot = 7'(grp(mm)) * (7'(nf) + 7'd1);
    if (ismem) begin
      if (i[28] || (unit && !(vs2 == 0 || whole || vlm || (fof && !isst)))) ok = 0;
      if (whole) begin
        evl = 8'((12'(nf) + 12'd1) << (3'd4 - 3'(mw)));
        ok &= vm && nf inside {3'd0, 3'd1, 3'd3, 3'd7} && 8'(vstart) < evl && (vd & 5'(nf)) == 0 && !(isst && mw != 0);
      end else if (vlm) begin evl = (vl + 8'd7) >> 3; ok &= vm && nf == 0 && mw == 0 && !vill && vstart < 7'd16; end
      else begin
        ok &= !vill && mm <= 3 && mm >= -3 && (vm || isst || vd != 0);
        if (idx) begin
          tot = 7'(grp(lm)) * (7'(nf) + 7'd1);
          ok &= al(vd, lm) && al(vs2, mm);
          if (!isst) begin
            ok &= !badov(vd, lm, sew, 0, vs2, mm, 3'(mw));
            if (nf != 0 && ov(vd, tot[3:0], vs2, grp(mm))) ok = 0;
          end
        end else ok &= al(vd, mm);
        ok &= tot <= 8 && 7'(vd) + tot <= 32 && 8'(vstart) < vlmax;
        // a register cannot supply operands of two element widths
        if (!vm && ((isst && vd == 0) || (idx && vs2 == 0))) ok = 0;
        if (idx && isst && 3'(mw) != sew && ov(vs2, grp(mm), vd, tot[3:0])) ok = 0;
      end
    end else if (isvc) begin
      logic [4:0] g; logic vsf;
      g = 5'(grp(lm)); vsf = f6 == 6'h29;
      ok = !vill && f3 == 3'd2 && vm && lm >= (eg256 ? 5'sd1 : 5'sd0) && vl[1:0] == 0 && vstart[1:0] == 0 && !(eg8 && (vl[2] || vstart[2])) && 8'(vstart) < vlmax
        && (sew == 2 || (sew == 3 && f6 inside {6'h2d, 6'h2e, 6'h2f}))
        && (f6 inside {6'h20, 6'h21, 6'h22, [6'h2a:6'h2f]} || (f6 == 6'h28 && vs1 inside {[5'd0:5'd3], 5'd16, 5'd17})
            || (vsf && vs1 inside {[5'd0:5'd3], 5'd7, 5'd16}))
        && al(vd, lm) && (vsf ? !ov(vd, g[3:0], vs2, 4'd1) : al(vs2, lm))
        && !(f6 inside {6'h20, 6'h2b, 6'h2d, 6'h2e, 6'h2f} && ov(vd, g[3:0], vs2, g[3:0]))
        && !(f6 inside {6'h2d, 6'h2e, 6'h2f} && ov(vd, g[3:0], vs1, g[3:0]))
        && !(f6 inside {6'h20, [6'h2c:6'h2f]} && !al(vs1, lm));
    end else if (!isset) begin
      ok = !vill;
      case (f3)
        3'd0: ok &= f6 inside {6'h00, 6'h01, 6'h14, 6'h15, 6'h35, 6'h02, [6'h04:6'h07], [6'h09:6'h0c], 6'h0e, [6'h10:6'h13], [6'h17:6'h1d], [6'h20:6'h23], 6'h25, [6'h27:6'h31]};
        3'd4: ok &= f6 inside {6'h00, 6'h01, 6'h14, 6'h15, 6'h35, [6'h02:6'h07], [6'h09:6'h0c], 6'h0e, 6'h0f, [6'h10:6'h13], [6'h17:6'h23], 6'h25, [6'h27:6'h2f]};
        3'd3: ok &= f6 inside {6'h00, 6'h14, 6'h15, 6'h35, 6'h03, [6'h09:6'h0c], 6'h0e, 6'h0f, 6'h10, 6'h11, [6'h17:6'h19], [6'h1c:6'h21], 6'h25, [6'h27:6'h2f]};
        3'd2: ok &= (f6 inside {6'h0c, 6'h0d} && sew == 3) || (bb1 && vs1[2:0] inside {3'd0, 3'd1, 3'd2, 3'd4, 3'd5, 3'd6}) || f6 inside {[6'h00:6'h0b], [6'h17:6'h27], 6'h29, 6'h2b, 6'h2d, 6'h2f, [6'h30:6'h38], [6'h3a:6'h3d], 6'h3f}
                    || mvxs || cpop || first || (ext && xk != 0 && vs1[4:3] == 0) || msbf || msof || msif || iota || (vid && vs2 == 0) || (dot4 && f6 != 6'h2e);
        3'd6: ok &= (f6 inside {6'h0c, 6'h0d} && sew == 3) || f6 inside {[6'h08:6'h0b], 6'h0e, 6'h0f, [6'h20:6'h27], 6'h29, 6'h2b, 6'h2d, 6'h2f, [6'h30:6'h38], [6'h3a:6'h3f]} || (mvsx && vs2 == 0) || dot4;
        3'd1: ok &= f6 inside {[6'h00:6'h0a], 6'h18, 6'h19, 6'h1b, 6'h1c, 6'h20, 6'h24, [6'h28:6'h34], 6'h36, 6'h38, [6'h3c:6'h3f]} || mvxs
                    || (fcv && vs1 inside {[5'd0:5'd3], 5'd6, 5'd7, [5'd8:5'd12], 5'd14, 5'd15, [5'd16:5'd23]}) || (fun1 && vs1 inside {5'd0, 5'd4, 5'd5, 5'd16});
        3'd5: ok &= f6 inside {6'h00, 6'h02, 6'h04, 6'h06, [6'h08:6'h0a], 6'h0e, 6'h0f, [6'h17:6'h19], [6'h1b:6'h1d], 6'h1f, 6'h20, 6'h21, 6'h24,
                               [6'h27:6'h30], 6'h32, 6'h34, 6'h36, 6'h38, [6'h3c:6'h3f]} || (mvsx && vs2 == 0);
        default: ok = 0;
      endcase
      if (opf) begin
        // 8-bit elements only as the integer side of a conversion
        ok &= fon && frm <= 3'd4 && (sew != 0 || (fcw && vs1[2:0] inside {3'd2, 3'd3}) || (fcn && vs1[2:0] inside {3'd0, 3'd1, 3'd6, 3'd7}));
        if (f6 == 6'h23 || (fvv && f6 == 6'h35)) ok = 0;
      end
      if ((widen | redw | narrow | fcn) && sew == 3) ok = 0;
      if (dot4 && sew != 2) ok = 0;
      if (opi && f6 == 6'h35 && sew == 3) ok = 0;
      if (opi && f6 inside {6'h10, 6'h12}) ok &= !vm;
      if (merge && vm) ok &= vs2 == 0;
      if ((mlog | compr | mvxs | mvsx) && !vm) ok = 0;
      if (vstart != 0) ok = 0;                                      // arithmetic never stops part way, so it cannot resume either
      if (mvnr) begin
        evl = 8'((12'(vs1) + 12'd1) << (3'd4 - sew));
        ok &= vm && vs1 inside {5'd0, 5'd1, 5'd3, 5'd7} && ((vd | vs2) & vs1) == 0;
      end else if (mvxs || mvsx) evl = 8'd1;
      else begin
        if (!maskd && !red && !cpop && !first) begin ok &= al(vd, md) && (vm || vd != 0); end
        if ((msbf | msof | msif) && !vm && vd == 0) ok = 0;
        if (!masks && !vid && !(merge && vm)) ok &= al(vs2, m2);
        if (vv && !onesrc && !mun && !un0 && !red && !mlog && !compr) ok &= al(vs1, m1);
        if (ext) ok &= sew >= 3'(xk);
        if (!red && !masks && !vid && !(merge && vm)) ok &= !badov(vd, maskd ? 5'sd0 : md, ed, maskd, vs2, m2, e2);
        if (vv && !red && !mlog && !onesrc && !mun && !un0 && !compr) ok &= !badov(vd, maskd ? 5'sd0 : md, ed, maskd, vs1, m1, e1);
        if (gath | gei16 | slup | sl1u | compr) ok &= !ov(vd, grp(lm), vs2, grp(lm));
        if (gath && vv) ok &= !ov(vd, grp(lm), vs1, grp(lm));
        if (gei16) ok &= !ov(vd, grp(lm), vs1, grp(m1));
        if (compr) ok &= !ov(vd, grp(lm), vs1, 4'd1);
        if (iota) ok &= !ov(vd, grp(lm), vs2, 4'd1);
        if (msbf | msof | msif) ok &= vd != vs2;
        // a register cannot supply operands of two element widths
        if (!vm && !masks && !vid && (vs2 == 0 || (vv && !onesrc && vs1 == 0))) ok = 0;
        if (vv && !onesrc && (w2 | narrow) && ov(vs1, grp(m1), vs2, grp(m2))) ok = 0;
        if (gei16 && sew != 1 && ov(vs1, grp(m1), vs2, grp(m2))) ok = 0;
        if (redw && ov(vs1, 4'd1, vs2, grp(m2))) ok = 0;
        if (widen && !fcw && f6[3:2] == 2'b11 && (ov(vd, grp(md), vs2, grp(m2)) || (vv && ov(vd, grp(md), vs1, grp(m1))))) ok = 0;
        if (compr && ov(vs1, 4'd1, vs2, grp(m2))) ok = 0;
        if (!FULLV && sew == 3 && ((opm && f6 inside {6'h24, 6'h26, 6'h27}) || (opi && !mvnr && f6 == 6'h27))) ok = 0;
      end
    end
    if (!von) ok = 0;
  end

