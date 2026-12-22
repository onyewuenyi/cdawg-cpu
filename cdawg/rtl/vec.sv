// vec.sv - vector unit: Zve64x with VLEN = 128.  Runs one instruction at a time, at the head of the reorder buffer,
// one element per cycle, so every trap is precise and vstart is always exact.
// Tail and masked-off elements are left undisturbed, which the agnostic settings also allow.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vec import ooo_pkg::*; (
  input  logic        clk, rst,
  input  logic        go,                    // held until fin
  input  logic [31:0] i,
  input  xlen_t       x1, x2,                // scalar operands
  input  logic        von,                   // mstatus.VS is not Off
  output logic        fin, exc,
  output logic        memexc,                // tval is an address
  output logic [3:0]  cause,
  output xlen_t       rd, tval,
  output logic        dirty,
  // vector CSRs
  input  logic        cw,
  input  logic [11:0] ca,
  input  xlen_t       cd,
  output xlen_t       vl_r, vtype_r,
  output logic [6:0]  vstart,
  output logic [1:0]  vxrm,
  output logic        vxsat,
  // memory, one aligned access at a time
  output logic        m_v, m_we, m_chk,      // m_chk: only check that the access is allowed
  output logic [1:0]  m_size,
  output xlen_t       m_a, m_wd,
  input  logic        m_done, m_exc,
  input  logic [3:0]  m_cause,
  input  xlen_t       m_rd
);
  localparam int VLEN = 128;
  localparam bit FULLV = 0;                  // the whole V extension, which adds 64-bit high multiplies to Zve64
  logic [VLEN-1:0] v [32];
  logic [7:0]      vl;
  logic            vill;
  logic [7:0]      vt;                       // vma vta vsew vlmul
  assign vl_r = 64'(vl); assign vtype_r = {vill, 55'b0, vt};

  // ---- fields
  wire [5:0] f6 = i[31:26]; wire vm = i[25]; wire [4:0] vs2 = i[24:20], vs1 = i[19:15], vd = i[11:7]; wire [2:0] f3 = i[14:12];
  wire isop = i[6:0] == 7'h57, isst = i[6:0] == 7'h27, ismem = !isop;
  wire isset = isop && f3 == 3'd7;
  wire opi = isop && f3 inside {3'd0, 3'd3, 3'd4}, opm = isop && f3 inside {3'd2, 3'd6};
  wire vv = f3 inside {3'd0, 3'd2}, vx = f3 inside {3'd4, 3'd6}, vi = f3 == 3'd3;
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
  wire widen  = opm && f6[5:4] == 2'b11;
  wire w2     = opm && f6 inside {[6'h34:6'h37]};                  // vs2 is already wide
  wire narrow = opi && f6 inside {[6'h2c:6'h2f]};
  wire redi   = opm && vv && f6[5:3] == 0;
  wire redw   = isop && f3 == 0 && f6 inside {6'h30, 6'h31};
  wire red    = redi | redw;
  wire cmp    = opi && f6[5:3] == 3'b011;
  wire cry    = opi && f6 inside {[6'h10:6'h13]};                  // vadc vmadc vsbc vmsbc
  wire cmask  = opi && f6 inside {6'h11, 6'h13};
  wire mlog   = opm && vv && f6[5:3] == 3'b011;
  wire un0    = opm && f6 == 6'h10;                                // vmv.x.s vcpop vfirst vmv.s.x
  wire mvxs   = un0 && vv && vs1 == 0, cpop = un0 && vv && vs1 == 5'd16, first = un0 && vv && vs1 == 5'd17, mvsx = un0 && vx;
  wire ext    = opm && vv && f6 == 6'h12;
  wire mun    = opm && vv && f6 == 6'h14;
  wire msbf   = mun && vs1 == 5'd1, msof = mun && vs1 == 5'd2, msif = mun && vs1 == 5'd3, iota = mun && vs1 == 5'd16, vid = mun && vs1 == 5'd17;
  wire compr  = opm && vv && f6 == 6'h17;
  wire gath   = opi && f6 == 6'h0c, gei16 = isop && f3 == 0 && f6 == 6'h0e;
  wire slup   = opi && !vv && f6 == 6'h0e, sldn = opi && !vv && f6 == 6'h0f;
  wire sl1u   = opm && vx && f6 == 6'h0e, sl1d = opm && vx && f6 == 6'h0f;
  wire merge  = opi && f6 == 6'h17;
  wire mvnr   = isop && vi && f6 == 6'h27;
  wire isdiv  = opm && f6[5:2] == 4'b1000;
  wire maskd  = cmp | cmask | mlog | msbf | msof | msif;           // the destination is a mask
  wire masks  = mlog | msbf | msof | msif | iota | cpop | first;   // vs2 is a mask
  wire [1:0] xk = 2'd0 - vs1[2:1];                                 // vf8 -> 3, vf4 -> 2, vf2 -> 1
  // element sizes, log2 bytes
  wire [2:0] ed = sew + 3'(widen | redw), e2 = ext ? sew - 3'(xk) : sew + 3'(narrow | w2), e1 = gei16 ? 3'd1 : sew + 3'(redw);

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
    end else if (!isset) begin
      ok = !vill;
      case (f3)
        3'd0: ok &= f6 inside {6'h00, 6'h02, [6'h04:6'h07], [6'h09:6'h0c], 6'h0e, [6'h10:6'h13], [6'h17:6'h1d], [6'h20:6'h23], 6'h25, [6'h27:6'h31]};
        3'd4: ok &= f6 inside {6'h00, [6'h02:6'h07], [6'h09:6'h0c], 6'h0e, 6'h0f, [6'h10:6'h13], [6'h17:6'h23], 6'h25, [6'h27:6'h2f]};
        3'd3: ok &= f6 inside {6'h00, 6'h03, [6'h09:6'h0c], 6'h0e, 6'h0f, 6'h10, 6'h11, [6'h17:6'h19], [6'h1c:6'h21], 6'h25, [6'h27:6'h2f]};
        3'd2: ok &= f6 inside {[6'h00:6'h0b], [6'h17:6'h27], 6'h29, 6'h2b, 6'h2d, 6'h2f, [6'h30:6'h38], [6'h3a:6'h3d], 6'h3f}
                    || mvxs || cpop || first || (ext && xk != 0 && vs1[4:3] == 0) || msbf || msof || msif || iota || (vid && vs2 == 0);
        3'd6: ok &= f6 inside {[6'h08:6'h0b], 6'h0e, 6'h0f, [6'h20:6'h27], 6'h29, 6'h2b, 6'h2d, 6'h2f, [6'h30:6'h38], [6'h3a:6'h3f]} || (mvsx && vs2 == 0);
        default: ok = 0;
      endcase
      if ((widen | redw | narrow) && sew == 3) ok = 0;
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
        if (vv && !ext && !mun && !un0 && !red && !mlog && !compr) ok &= al(vs1, m1);
        if (ext) ok &= sew >= 3'(xk);
        if (!red && !masks && !vid && !(merge && vm)) ok &= !badov(vd, maskd ? 5'sd0 : md, ed, maskd, vs2, m2, e2);
        if (vv && !red && !mlog && !ext && !mun && !un0 && !compr) ok &= !badov(vd, maskd ? 5'sd0 : md, ed, maskd, vs1, m1, e1);
        if (gath | gei16 | slup | sl1u | compr) ok &= !ov(vd, grp(lm), vs2, grp(lm));
        if (gath && vv) ok &= !ov(vd, grp(lm), vs1, grp(lm));
        if (gei16) ok &= !ov(vd, grp(lm), vs1, grp(m1));
        if (compr) ok &= !ov(vd, grp(lm), vs1, 4'd1);
        if (iota) ok &= !ov(vd, grp(lm), vs2, 4'd1);
        if (msbf | msof | msif) ok &= vd != vs2;
        // a register cannot supply operands of two element widths
        if (!vm && !masks && !vid && (vs2 == 0 || (vv && !ext && vs1 == 0))) ok = 0;
        if (vv && !ext && (w2 | narrow) && ov(vs1, grp(m1), vs2, grp(m2))) ok = 0;
        if (gei16 && sew != 1 && ov(vs1, grp(m1), vs2, grp(m2))) ok = 0;
        if (redw && ov(vs1, 4'd1, vs2, grp(m2))) ok = 0;
        if (widen && f6[3:2] == 2'b11 && (ov(vd, grp(md), vs2, grp(m2)) || (vv && ov(vd, grp(md), vs1, grp(m1))))) ok = 0;
        if (compr && ov(vs1, 4'd1, vs2, grp(m2))) ok = 0;
        if (!FULLV && sew == 3 && ((opm && f6 inside {6'h24, 6'h26, 6'h27}) || (opi && !mvnr && f6 == 6'h27))) ok = 0;
      end
    end
    if (!von) ok = 0;
  end

  // ---- element access
  function automatic xlen_t zx(input xlen_t a, input logic [2:0] e);
    case (e[1:0]) 0: return 64'(a[7:0]); 1: return 64'(a[15:0]); 2: return 64'(a[31:0]); default: return a; endcase
  endfunction
  function automatic xlen_t sx(input xlen_t a, input logic [2:0] e);
    case (e[1:0]) 0: return {{56{a[7]}}, a[7:0]}; 1: return {{48{a[15]}}, a[15:0]}; 2: return {{32{a[31]}}, a[31:0]}; default: return a; endcase
  endfunction
  function automatic logic [8:0] loc(input logic [4:0] r, input logic [7:0] n, input logic [2:0] e);   // {register, byte}
    return {r, 4'b0} + (9'(n) << e);
  endfunction
  function automatic xlen_t get(input logic [8:0] l); return 64'(v[l[8:4]] >> {l[3:0], 3'b0}); endfunction

  // ---- one element
  typedef enum logic [2:0] {V_RUN, V_DIV, V_REQ, V_GAP, V_LAST} vst_t;
  vst_t        st;
  logic        run;                          // under way: n and the accumulators are valid
  logic [7:0]  n, cnt;
  logic [2:0]  seg, byt;
  logic        prb;                          // a misaligned element is checked in full before any of it moves
  xlen_t       acc, mbuf;
  logic        seen, sat_a;
  xlen_t       a, b, d, au, as, bu, bs, r, imm;
  logic        act, wr, mr, sat, cin;
  logic [7:0]  wn;                           // element written
  logic [63:0] ix; logic ixok;
  logic [6:0]  W; logic [6:0] sh;
  logic signed [127:0] p, t;
  logic signed [65:0]  s;
  function automatic logic signed [127:0] rnd(input logic signed [127:0] x, input logic [6:0] k, input logic [1:0] mode);
    logic h, low, c; logic signed [127:0] x2k;
    h = k != 0 && x[k - 7'd1]; low = |(x & ((128'd1 << k) - 128'd1) & ~(k == 0 ? 128'd0 : 128'd1 << (k - 7'd1)));
    case (mode) 0: c = h; 1: c = h && (low || x[k]); 2: c = 0; default: c = !x[k] && (h || low); endcase
    x2k = x >>> k;                          // kept apart so that the unsigned carry does not make the shift logical
    return x2k + 128'(c);
  endfunction
  function automatic logic fits(input logic signed [127:0] x, input logic [2:0] e, input logic sg);
    return sg ? x == 128'($signed(sx(64'(x), e))) : x == {64'b0, zx(64'(x), e)};
  endfunction
  wire uimm = f6 inside {6'h0c, 6'h0e, 6'h0f, 6'h25, [6'h28:6'h2f]};
  wire [6:0] n7 = n[6:0];
  always_comb begin
    act = vm || v[0][n7] || merge || (cry && !cmask); wr = 1; wn = n; sat = 0; mr = 0; r = '0; p = '0; t = '0; s = '0;
    W = 7'd8 << sew[1:0];
    // which element of vs2 is read
    ix = 64'(n); ixok = 1;
    imm = vx ? x1 : uimm ? 64'(vs1) : {{59{vs1[4]}}, vs1};
    b = vv ? get(loc(vs1, red ? 8'd0 : n, e1)) : imm;
    bu = zx(b, e1); bs = sx(b, e1);
    if (gath | gei16) begin ix = vv ? bu : imm; ixok = ix < 64'(vlmax); end
    if (sldn) begin ix = imm + 64'(n); ixok = imm < 64'(vlmax) && ix < 64'(vlmax); end
    if (slup) begin ix = 64'(n) - imm; wr = 64'(n) >= imm; end
    if (sl1u) ix = 64'(n) - 64'd1;
    if (sl1d) ix = 64'(n) + 64'd1;
    a = ixok ? get(loc(vs2, ix[7:0], e2)) : '0;
    au = zx(a, e2); as = sx(a, e2);
    d = get(loc(vd, n, ed));
    cin = cry && !vm && v[0][n7];
    sh = 7'(bu[5:0]) & (narrow ? {W[5:0], 1'b0} - 7'd1 : W - 7'd1);
    if (opi) case (f6)
      6'h00: r = a + b;
      6'h02: r = a - b;
      6'h03: r = b - a;
      6'h04: r = au < bu ? au : bu;
      6'h05: r = $signed(as) < $signed(bs) ? as : bs;
      6'h06: r = au < bu ? bu : au;
      6'h07: r = $signed(as) < $signed(bs) ? bs : as;
      6'h09: r = a & b;
      6'h0a: r = a | b;
      6'h0b: r = a ^ b;
      6'h10, 6'h11: begin s = 66'(au) + 66'(bu) + 66'(cin); r = s[63:0]; mr = s[W]; end
      6'h12, 6'h13: begin s = 66'(au) - 66'(bu) - 66'(cin); r = s[63:0]; mr = s[65]; end
      6'h17: r = (vm || v[0][n7]) ? b : a;
      6'h18: mr = au == bu;
      6'h19: mr = au != bu;
      6'h1a: mr = au < bu;
      6'h1b: mr = $signed(as) < $signed(bs);
      6'h1c: mr = au <= bu;
      6'h1d: mr = $signed(as) <= $signed(bs);
      6'h1e: mr = au > bu;
      6'h1f: mr = $signed(as) > $signed(bs);
      6'h20: begin t = 128'(au) + 128'(bu); sat = !fits(t, sew, 0); r = sat ? '1 : t[63:0]; end
      6'h22: begin sat = au < bu; r = sat ? '0 : au - bu; end
      6'h21, 6'h23: begin t = f6[1] ? 128'($signed(as)) - 128'($signed(bs)) : 128'($signed(as)) + 128'($signed(bs));
                          sat = !fits(t, sew, 1); r = !sat ? t[63:0] : t[127] ? 64'd1 << (W - 7'd1) : ~(64'd1 << (W - 7'd1)); end
      6'h25: r = a << sh;
      6'h27: if (mvnr) r = a;
             else begin p = 128'($signed(as)) * 128'($signed(bs)); t = rnd(p, W - 7'd1, vxrm); sat = !fits(t, sew, 1); r = sat ? ~(64'd1 << (W - 7'd1)) : t[63:0]; end
      6'h28, 6'h2c: r = au >> sh;
      6'h29, 6'h2d: r = 64'($signed(as) >>> sh);
      6'h2a: r = 64'(rnd(128'(au), sh, vxrm));
      6'h2b: r = 64'(rnd(128'($signed(as)), sh, vxrm));
      6'h2e: begin t = rnd(128'(au), sh, vxrm); sat = !fits(t, sew, 0); r = sat ? '1 : t[63:0]; end
      6'h2f: begin t = rnd(128'($signed(as)), sh, vxrm); sat = !fits(t, sew, 1); r = !sat ? t[63:0] : t[127] ? 64'd1 << (W - 7'd1) : ~(64'd1 << (W - 7'd1)); end
      default: r = a;                                                       // gathers and slides
    endcase
    if (opm) case (f6)
      6'h08: r = 64'(rnd(128'(au) + 128'(bu), 7'd1, vxrm));
      6'h09: r = 64'(rnd(128'($signed(as)) + 128'($signed(bs)), 7'd1, vxrm));
      6'h0a: r = 64'(rnd(128'(au) - 128'(bu), 7'd1, vxrm));
      6'h0b: r = 64'(rnd(128'($signed(as)) - 128'($signed(bs)), 7'd1, vxrm));
      6'h0e: r = n == 0 ? x1 : a;
      6'h0f: r = n + 8'd1 == vl ? x1 : a;
      6'h10: r = x1;
      6'h12: r = vs1[0] ? as : au;
      6'h14: begin r = iota ? 64'(cnt) : 64'(n); mr = msbf ? !(seen || v[vs2][n7]) : msif ? !seen : (!seen && v[vs2][n7]); end
      6'h17: begin r = a; wn = cnt; wr = v[vs1][n7]; end
      6'h18: mr = v[vs2][n7] & ~v[vs1][n7];
      6'h19: mr = v[vs2][n7] & v[vs1][n7];
      6'h1a: mr = v[vs2][n7] | v[vs1][n7];
      6'h1b: mr = v[vs2][n7] ^ v[vs1][n7];
      6'h1c: mr = v[vs2][n7] | ~v[vs1][n7];
      6'h1d: mr = ~(v[vs2][n7] & v[vs1][n7]);
      6'h1e: mr = ~(v[vs2][n7] | v[vs1][n7]);
      6'h1f: mr = ~(v[vs2][n7] ^ v[vs1][n7]);
      6'h24: r = 64'((128'(au) * 128'(bu)) >> W);
      6'h25: r = a * b;
      6'h26: r = 64'((128'($signed(as)) * 128'(bu)) >>> W);
      6'h27: r = 64'((128'($signed(as)) * 128'($signed(bs))) >>> W);
      6'h29: r = d * b + a;                                                 // vmadd: vd = vs1*vd + vs2
      6'h2b: r = a - d * b;
      6'h2d: r = d + a * b;
      6'h2f: r = d - a * b;
      6'h30, 6'h34: r = au + bu;
      6'h31, 6'h35: r = as + bs;
      6'h32, 6'h36: r = au - bu;
      6'h33, 6'h37: r = as - bs;
      6'h38: r = au * bu;
      6'h3a: r = as * bu;
      6'h3b: r = as * bs;
      6'h3c: r = d + au * bu;
      6'h3d: r = d + as * bs;
      6'h3e: r = d + as * bu;                                               // vwmaccus: unsigned scalar, signed vs2
      6'h3f: r = d + au * bs;
      default: r = a;
    endcase
    if (red) case (redw ? {5'h1f, f6[0]} : f6)
      6'h00: r = acc + a;
      6'h01: r = acc & a;
      6'h02: r = acc | a;
      6'h03: r = acc ^ a;
      6'h04: r = zx(acc, sew) < au ? acc : a;
      6'h05: r = $signed(sx(acc, sew)) < $signed(as) ? acc : a;
      6'h06: r = zx(acc, sew) < au ? a : acc;
      6'h07: r = $signed(sx(acc, sew)) < $signed(as) ? a : acc;
      6'h3e: r = acc + au;
      default: r = acc + as;
    endcase
  end

  // ---- division, one bit per cycle
  logic [63:0] dq, dr, dv; logic [6:0] dc;
  wire         dsg = f6[0], drem = f6[1];
  wire         na = dsg && as[63], nb = dsg && bs[63];
  wire [64:0]  dsub = {dr, dq[63]} - {1'b0, dv};
  wire [63:0]  dres = bu == 0 ? (drem ? a : '1) : drem ? (na ? -dr : dr) : (na ^ nb) ? -dq : dq;

  // ---- memory element
  wire [2:0]   me = 3'(idx ? sew[1:0] : mw);
  wire [3:0]   nb_ = 4'd1 << me[1:0];
  wire [3:0]   regs = grp(idx ? lm : mm);
  wire [2:0]   lastseg = whole ? 3'd0 : nf;
  xlen_t       ixq;                          // index, kept because the load may overwrite its register
  xlen_t       ea; logic mis; logic [8:0] ml; xlen_t sd;
  always_comb begin
    ea = x1 + 64'(seg) * 64'(nb_);
    if (idx) ea = ea + ixq;
    else if (strd) ea = ea + 64'(n) * x2;
    else ea = ea + 64'(n) * (whole ? 64'(nb_) : 64'(nb_) * (64'(nf) + 64'd1));
    if (whole) ea = x1 + 64'(n) * 64'(nb_);
    mis = |(ea[2:0] & 3'(nb_ - 4'd1));
    ml = loc(vd + (whole ? 5'd0 : 5'(seg) * 5'(regs)), n, me);
    sd = get(ml);
    m_chk = prb && mis; m_v = st == V_REQ && go; m_we = isst; m_size = mis ? 2'd0 : me[1:0]; m_a = ea + 64'(byt); m_wd = sd >> {byt, 3'b0};
  end

  logic step;                                // finished with element n
  wire  over = n >= evl;
  wire  mact = vm || v[0][n7];
  always_comb begin
    fin = 0; exc = 0; memexc = 0; cause = 4'd2; rd = '0; tval = m_a; dirty = 0;
    if (go) begin
      if (isset) begin fin = 1; exc = !von; rd = 64'(nvl); end
      else if (!ok) begin fin = 1; exc = 1; end
      else if (st == V_LAST) begin fin = 1; rd = mvxs ? sx(v[vs2][63:0], sew) : first ? (seen ? 64'(cnt) : '1) : 64'(cnt); end
      else if (st == V_REQ && m_done && m_exc && !(fof && n != 0)) begin fin = 1; exc = 1; memexc = 1; cause = m_cause; end
    end
    dirty = fin && !exc && !isst;
  end
  task automatic put(input logic [8:0] l, input xlen_t x, input logic [2:0] e);
    for (int k = 0; k < 8; k++) if (k < (1 << e)) v[l[8:4]][{l[3:0] + 4'(k), 3'b0} +: 8] <= x[k*8 +: 8];
  endtask
  always_ff @(posedge clk)
    if (rst) begin
      vl <= 0; vill <= 1; vt <= 0; vstart <= 0; vxrm <= 0; vxsat <= 0; run <= 0; st <= V_RUN;
      for (int k = 0; k < 32; k++) v[k] <= '0;
    end else begin
      if (cw) case (ca)
        12'h008: vstart <= cd[6:0];
        12'h009: vxsat <= cd[0];
        12'h00a: vxrm <= cd[1:0];
        12'h00f: begin vxsat <= cd[0]; vxrm <= cd[2:1]; end
        default: ;
      endcase
      if (!go || fin) begin run <= 0; st <= V_RUN; end
      if (go && fin && !exc) begin
        vstart <= 0;
        if (isset) begin vill <= nill; vt <= nill ? 8'b0 : nt[7:0]; vl <= nvl; end
      end
      if (go && fin && memexc) vstart <= n7;
      if (go && !fin) begin
        if (!run) begin
          run <= 1; n <= 8'(vstart); cnt <= 0; seg <= 0; byt <= 0; seen <= 0; mbuf <= 0; acc <= get(loc(vs1, 8'd0, e1)); st <= V_RUN;
        end else case (st)
          V_RUN:
            if (over || mvxs) begin
              if (red && vl != 0) put({vd, 4'b0}, acc, ed);
              st <= V_LAST;
            end else if (ismem) begin if (mact) begin st <= V_REQ; mbuf <= 0; byt <= 0; prb <= 1; ixq <= zx(get(loc(vs2, n, 3'(mw))), 3'(mw)); end else n <= n + 1; end
            else if (isdiv && act) begin st <= V_DIV; dq <= na ? -as : au; dv <= nb ? -bs : bu; dr <= 0; dc <= 7'd64; end
            else begin
              n <= n + 1;
              if (cpop) begin if (act && v[vs2][n7]) cnt <= cnt + 1; end
              else if (first) begin if (act && v[vs2][n7]) begin seen <= 1; cnt <= n; st <= V_LAST; end end
              else if (red) begin if (act) acc <= r; end
              else if (mvsx) begin if (vl != 0) put({vd, 4'b0}, x1, sew); end
              else if (maskd) begin
                if (act || cmask) v[vd][n7] <= mr;
                if (act && (msbf | msof | msif) && v[vs2][n7]) seen <= 1;
              end else if (act && wr) begin
                put(loc(vd, wn, ed), r, ed); if (sat) vxsat <= 1;
                if (compr) cnt <= cnt + 1;
              end
              if (iota && act && v[vs2][n7]) cnt <= cnt + 1;
            end
          V_DIV:
            if (dc != 0) begin
              dc <= dc - 1;
              if (!dsub[64]) begin dr <= dsub[63:0]; dq <= {dq[62:0], 1'b1}; end else begin dr <= {dr[62:0], dq[63]}; dq <= {dq[62:0], 1'b0}; end
            end else begin put(loc(vd, n, ed), dres, ed); n <= n + 1; st <= V_RUN; end
          V_REQ:
            if (m_done) begin
              if (m_exc) begin vl <= n; st <= V_LAST; end                   // fault-only-first: shorten the vector
              else begin
                if (!isst && !m_chk) begin
                  if (!mis) put(ml, m_rd, me);
                  else begin
                    mbuf[{byt, 3'b0} +: 8] <= m_rd[7:0];
                    if (4'(byt) + 4'd1 == nb_) put(ml, mbuf & ~(64'hff << {byt, 3'b0}) | 64'(m_rd[7:0]) << {byt, 3'b0}, me);
                  end
                end
                st <= V_GAP;
              end
            end
          V_GAP:                                                            // the port needs a cycle between requests
            if (mis && 4'(byt) + 4'd1 != nb_) begin byt <= byt + 1; st <= V_REQ; end
            else if (m_chk) begin byt <= 0; prb <= 0; st <= V_REQ; end
            else begin
              byt <= 0; prb <= 1;
              if (seg != lastseg) begin seg <= seg + 1; st <= V_REQ; end else begin seg <= 0; n <= n + 1; st <= V_RUN; end
            end
          default: ;
        endcase
      end
    end
endmodule
