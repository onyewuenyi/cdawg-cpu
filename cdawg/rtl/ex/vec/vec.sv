// vec.sv - vector unit: V, Zvfh, Zvbb, Zvbc and vector crypto with VLEN = 128.  Holds the registers.  Runs one instruction at a time, at the head of the reorder buffer,
// one element per cycle, so every trap is precise and vstart is always exact.
// Tail and masked-off elements are left undisturbed, which the agnostic settings also allow.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vec import ooo_pkg::*; #(parameter int NVR = 1, NVW = 1) (
  input  logic        clk, rst,
  input  logic        go,                    // held until fin
  input  logic [31:0] i,
  input  xlen_t       x1, x2,                // scalar operands
  input  logic        don,                   // the draft dot-product instructions are enabled
  input  logic        von, fon,              // mstatus.VS, mstatus.FS is not Off
  input  logic [2:0]  frm,
  output logic [4:0]  ffl,                   // floating-point flags
  output logic        fin, exc,
  output logic        memexc,                // tval is an address
  output logic [3:0]  cause,
  output xlen_t       rd, tval,
  output logic        dirty,
  // vector CSRs
  input  logic        cw,
  input  logic [11:0] ca,
  input  xlen_t       cd,
  input  logic [7:0]  vl,
  output logic        vlw,                   // a new vl
  output xlen_t       vld, vtype_r,
  output logic [7:0]  vt,                    // vma vta vsew vlmul
  output logic        vill,
  input  logic        vtw,                   // vtype from a committed vsetvli
  input  logic [7:0]  vtd,
  output logic [6:0]  vstart,
  output logic [1:0]  vxrm,
  output logic        vxsat,
  // memory, one aligned access at a time
  output logic        m_v, m_we, m_chk,      // m_chk: only check that the access is allowed
  output logic [1:0]  m_size,
  output xlen_t       m_a, m_wd,
  input  logic        m_done, m_exc,
  input  logic [3:0]  m_cause,
  input  xlen_t       m_rd,
  // register file ports of the fast pipes
  input  logic [31:0][VPL-1:0] mp,           // where the architectural registers are
  input  preg_t [NVR-1:0]      fr_p,
  output vreg_t [NVR-1:0]      fr_d,
  input  logic  [NVW-1:0]      fw_v,
  input  preg_t [NVW-1:0]      fw_p,
  input  vreg_t [NVW-1:0]      fw_d,
  input  logic                 cp_v,         // copy the register of name cp_r, before this unit starts
  input  logic [4:0]           cp_r,
  input  logic [VPL-1:0]       cp_d
);
  localparam int VLEN = 128;
  logic [VLEN-1:0] v [NVPR];                 // the physical registers, shared with the fast pipes
  always_comb for (int k = 0; k < NVR; k++) fr_d[k] = v[fr_p[k][VPL-1:0]];
  assign vtype_r = {vill, 55'b0, vt};

  logic isset;
  `include "vfields.svh"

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
  function automatic xlen_t get(input logic [8:0] l); return 64'(v[mp[l[8:4]]] >> {l[3:0], 3'b0}); endfunction

  // ---- one element
  typedef enum logic [2:0] {V_RUN, V_DIV, V_REQ, V_GAP, V_LAST, V_FP, V_FDIV, V_VC} vst_t;
  vst_t        st;
  logic        run;                          // under way: n and the accumulators are valid
  logic [7:0]  n, cnt;
  wire         over = n >= evl;
  xlen_t       xs;                           // scalar operand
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
  wire uimm = f6 inside {6'h0c, 6'h0e, 6'h0f, 6'h25, 6'h35, [6'h28:6'h2f]};
  wire [6:0] n7 = n[6:0];
  always_comb begin
    act = vm || v[mp[0]][n7] || merge || (cry && !cmask); wr = 1; wn = n; sat = 0; mr = 0; r = '0; p = '0; t = '0; s = '0;
    W = 7'd8 << sew[1:0];
    // which element of vs2 is read
    ix = 64'(n); ixok = 1;
    imm = vx ? xs : rot ? 64'({f6[0], vs1}) : uimm ? 64'(vs1) : {{59{vs1[4]}}, vs1};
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
    cin = cry && !vm && v[mp[0]][n7];
    sh = 7'(bu[5:0]) & (narrow | wsll ? {W[5:0], 1'b0} - 7'd1 : W - 7'd1);
    if (opi) case (f6)
      6'h00: r = a + b;
      6'h01: r = a & ~b;
      6'h14, 6'h15: begin
        logic [6:0] k; k = f6[0] && !vi ? -sh & (W - 7'd1) : sh; r = (au >> k) | (a << (W - k)); end
      6'h35: r = au << sh;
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
      6'h17: r = (vm || v[mp[0]][n7]) ? b : a;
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
    if (opm | (opf & !fpu)) case (f6)
      6'h08: r = 64'(rnd(128'(au) + 128'(bu), 7'd1, vxrm));
      6'h09: r = 64'(rnd(128'($signed(as)) + 128'($signed(bs)), 7'd1, vxrm));
      6'h0a: r = 64'(rnd(128'(au) - 128'(bu), 7'd1, vxrm));
      6'h0b: r = 64'(rnd(128'($signed(as)) - 128'($signed(bs)), 7'd1, vxrm));
      6'h0e: r = n == 0 ? xs : a;
      6'h0f: r = n + 8'd1 == vl ? xs : a;
      6'h10: r = xs;
      6'h0c, 6'h0d: begin
        logic [127:0] c; c = '0;
        for (int k = 0; k < 64; k++) if (b[k]) c ^= 128'(a) << k;
        r = f6[0] ? c[127:64] : c[63:0]; end
      6'h12: if (ext) r = vs1[0] ? as : au;
             else begin
               logic [6:0] c; c = 0;
               case (vs1[2:0])
                 3'd0: for (int k = 0; k < 64; k++) r[k] = a[(k / 8) * 8 + 7 - k % 8];
                 3'd1: for (int k = 0; k < 8; k++) if (k < (1 << sew)) r[8*k +: 8] = a[8*((1 << sew) - 1 - k) +: 8];
                 3'd2: for (int k = 0; k < 64; k++) if (k < 32'(W)) r[k] = a[32'(W) - 1 - k];
                 3'd4: begin c = W; for (int k = 0; k < 64; k++) if (au[k]) c = W - 7'd1 - 7'(k); r = 64'(c); end
                 3'd5: begin c = W; for (int k = 63; k >= 0; k--) if (au[k]) c = 7'(k); r = 64'(c); end
                 default: begin for (int k = 0; k < 64; k++) c += 7'(au[k]); r = 64'(c); end
               endcase
             end
      6'h14: begin r = iota ? 64'(cnt) : 64'(n); mr = msbf ? !(seen || v[mp[vs2]][n7]) : msif ? !seen : (!seen && v[mp[vs2]][n7]); end
      6'h17: if (opm) begin r = a; wn = cnt; wr = v[mp[vs1]][n7]; end else r = (vm || v[mp[0]][n7]) ? b : a;
      6'h18: mr = v[mp[vs2]][n7] & ~v[mp[vs1]][n7];
      6'h19: mr = v[mp[vs2]][n7] & v[mp[vs1]][n7];
      6'h1a: mr = v[mp[vs2]][n7] | v[mp[vs1]][n7];
      6'h1b: mr = v[mp[vs2]][n7] ^ v[mp[vs1]][n7];
      6'h1c: mr = v[mp[vs2]][n7] | ~v[mp[vs1]][n7];
      6'h1d: mr = ~(v[mp[vs2]][n7] & v[mp[vs1]][n7]);
      6'h1e: mr = ~(v[mp[vs2]][n7] | v[mp[vs1]][n7]);
      6'h1f: mr = ~(v[mp[vs2]][n7] ^ v[mp[vs1]][n7]);
      6'h24: r = 64'((128'(au) * 128'(bu)) >> W);
      6'h25: r = a * b;
      6'h26: r = 64'((128'($signed(as)) * 128'(bu)) >>> W);
      6'h27: r = 64'((128'($signed(as)) * 128'($signed(bs))) >>> W);
      6'h29: r = d * b + a;                                                 // vmadd: vd = vs1*vd + vs2
      6'h2b: r = a - d * b;
      6'h2d: r = d + a * b;
      6'h28, 6'h2a, 6'h2c, 6'h2e: begin                                     // vdot4: four products of bytes
        logic signed [31:0] s; s = d[31:0];
        for (int j = 0; j < 4; j++) s = s + 32'($signed({(f6[2] ^ f6[1]) & a[8*j + 7], a[8*j +: 8]}) * $signed({f6[2] & b[8*j + 7], b[8*j +: 8]}));
        r = 64'(s); end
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

  // ---- floating point: each element becomes the scalar instruction that does the same
  function automatic xlen_t box(input xlen_t x, input logic [2:0] e);
    return e == 1 ? {48'hffff_ffff_ffff, x[15:0]} : e == 2 ? {32'hffff_ffff, x[31:0]} : x;
  endfunction
  function automatic xlen_t f2w(input xlen_t x, input logic [2:0] e);      // to twice the width, exactly; signalling NaNs stay signalling
    logic s; logic [10:0] ex; logic [22:0] f; logic [4:0] lz;
    s = e == 1 ? x[15] : x[31]; f = e == 1 ? {x[9:0], 13'b0} : x[22:0]; ex = e == 1 ? 11'(x[14:10]) : 11'(x[30:23]);
    lz = 0;
    for (int k = 0; k < 23; k++) if (f[k]) lz = 5'(22 - k);
    if (ex == (e == 1 ? 11'h1f : 11'hff)) ex = e == 1 ? 11'hff : 11'h7ff;
    else if (ex != 0) ex = ex + (e == 1 ? 11'd112 : 11'd896);
    else if (f != 0) begin ex = (e == 1 ? 11'd112 : 11'd896) - 11'(lz); f = f << (lz + 5'd1); end
    return e == 1 ? {32'hffff_ffff, s, ex[7:0], f} : {s, ex, f, 29'b0};
  endfunction
  function automatic logic [1:0] ffmt(input logic [2:0] e); return e == 1 ? 2'b10 : e == 2 ? 2'b00 : 2'b01; endfunction
  // a scalar operand that is not properly boxed counts as a NaN
  assign xs = !fvf ? x1 : sew == 1 ? (&x1[63:16] ? x1 : 64'h7e00) : sew == 2 ? (&x1[63:32] ? x1 : 64'h7fc0_0000) : x1;
  wire         fsqrt = fun1 && vs1 == 0, fest = fun1 && vs1[4:2] == 3'b001;
  wire         fdv = fsqrt || (opf && f6 inside {6'h20, 6'h21});
  wire         fc2i = fcv && vs1[2:0] inside {3'd0, 3'd1, 3'd6, 3'd7}, fi2c = fcv && vs1[2:0] inside {3'd2, 3'd3};
  logic [31:0] fi;
  xlen_t       fa, fb, fc, fy, fy2, fye, fres;
  logic [4:0]  fl1, fl2, fle, ffe;
  logic        fd_done;
  always_comb begin
    xlen_t A, B, D;
    logic [1:0] m; logic [2:0] w; logic [2:0] rm;
    w = widen | redw ? sew + 3'd1 : sew; m = ffmt(w); rm = 3'd7;
    A = (widen && !w2 && !fcv) || redw ? f2w(a, sew) : box(a, e2);
    B = widen && !fcv ? f2w(b, sew) : box(b, e1);
    D = box(red ? acc : d, ed);
    fa = A; fb = B; fc = D;
    fi = {5'b00000, m, 10'b0, rm, 5'b0, 7'h53};
    casez (f6)
      6'b00_0000, 6'b11_0000, 6'b11_0100: ;                                                             // add
      6'b00_0010, 6'b11_0010, 6'b11_0110: fi[31:27] = 5'b00001;                                         // subtract
      6'b10_0111: begin fi[31:27] = 5'b00001; fa = B; fb = A; end                                       // reversed
      6'b00_0001, 6'b00_0011, 6'b11_0001, 6'b11_0011: begin fa = D; fb = A; end                         // sums
      6'b00_0101, 6'b00_0111: begin fi[31:27] = 5'b00101; fi[14:12] = {2'b0, f6[1]}; fa = D; fb = A; end
      6'b00_0100, 6'b00_0110: begin fi[31:27] = 5'b00101; fi[14:12] = {2'b0, f6[1]}; end                // minimum, maximum
      6'b00_1000, 6'b00_1001, 6'b00_1010: begin fi[31:27] = 5'b00100; fi[14:12] = {1'b0, f6[1:0]}; end  // sign injection
      6'b01_1000, 6'b01_1100: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd2; end                         // equal, not equal
      6'b01_1001: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd0; end
      6'b01_1011: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd1; end
      6'b01_1101: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd1; fa = B; fb = A; end
      6'b01_1111: begin fi[31:27] = 5'b10100; fi[14:12] = 3'd0; fa = B; fb = A; end
      6'b10_0000: fi[31:27] = 5'b00011;                                                                 // divide
      6'b10_0001: begin fi[31:27] = 5'b00011; fa = B; fb = A; end
      6'b10_0100, 6'b11_1000: fi[31:27] = 5'b00010;                                                     // multiply
      6'b10_1???, 6'b11_11??: begin                                                                     // multiply and add
        fi[6:0] = {3'b100, f6[0], f6[1] ^ f6[0], 2'b11};
        fa = B; if (!f6[2]) begin fb = D; fc = A; end else fb = A;
      end
      6'b01_0011: if (fsqrt) fi[31:27] = 5'b01011; else begin fi[31:27] = 5'b11100; fi[14:12] = 3'd1; end
      6'b01_0010:                                                                                       // conversions
        if (fc2i) begin fi = {5'b11000, ffmt(e2), 3'b0, 1'b1, !vs1[0], 5'b0, vs1[2] ? 3'd1 : 3'd7, 5'b0, 7'h53}; end
        else if (fi2c) begin fi = {5'b11010, ffmt(ed), 3'b0, 1'b1, !vs1[0], 5'b0, 3'd7, 5'b0, 7'h53}; fa = vs1[0] ? as : au; end
        else fi = {5'b01000, ffmt(ed), 3'b0, ffmt(e2), 5'b0, vs1[0] ? 3'd1 : 3'd7, 5'b0, 7'h53};
      default: ;
    endcase
    if (fc2i || fi2c) fi[21:20] = {1'b1, !vs1[0]};
  end
  wire fdstart = go && run && st == V_RUN && !over && fpu && act && fdv;
  logic yv;                                  // the operands stay the same throughout; the operation enters so that its result is there when dc is 0
  fp_arith_pipe fp(.clk, .rst, .v(st == V_FP && dc == 7'd4 && !fest), .frm, .instr(fi), .a(fa), .b(fb), .c(fc), .y(fy), .fl(fl1), .yv);
  fp_result: assert property (@(posedge clk) disable iff (rst) st == V_FP && dc == 0 && !fest |-> yv);
  fp_divsqrt_pipe fd(.clk, .rst, .start(fdstart), .kill(1'b0), .frm, .instr(fi), .a(fa), .b(fb), .busy(), .done(fd_done), .y(fy2), .fl(fl2));
  vfest est(.x(a), .e(sew), .sq(!vs1[0]), .frm, .y(fye), .fl(fle));
  always_comb begin
    fres = fdv ? fy2 : fest ? fye : fy; ffe = fdv ? fl2 : fest ? fle : fl1;
    if (cmp && f6 == 6'h1c) fres[0] = !fy[0];
    if (fcv && vs1[2:0] == 3'd5) fres[0] = fy[0] | fl1[0];                  // round to odd
    if (fc2i && ed != 3 && !fits(vs1[0] ? 128'($signed(fy)) : {64'b0, fy}, ed, vs1[0])) begin
      ffe = 5'b10000;                                                       // out of range for a small integer
      fres = !vs1[0] ? '1 : fy[63] ? 64'd1 << (7'd8 * 7'(4'd1 << ed) - 7'd1) : ~(64'd1 << (7'd8 * 7'(4'd1 << ed) - 7'd1));
    end
  end

  // ---- crypto: whole element groups
  wire  [4:0]   vcr = 5'((9'(n) << sew) >> 4), vcs = f6 == 6'h29 ? 5'd0 : vcr;
  logic [255:0] vcy;
  vcrypto vc(.clk, .en(1'b1), .f6, .vs1f(vs1), .w64(sew == 3), .d({v[mp[vd + vcr + 5'd1]], v[mp[vd + vcr]]}), .a({v[mp[vs2 + vcs + 5'd1]], v[mp[vs2 + vcs]]}),
    .b({v[mp[vs1 + vcr + 5'd1]], v[mp[vs1 + vcr]]}), .y(vcy));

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
  wire  mact = vm || v[mp[0]][n7];
  always_comb begin
    fin = 0; exc = 0; memexc = 0; cause = 4'd2; rd = '0; tval = m_a; dirty = 0;
    if (go) begin
      if (isset) begin fin = 1; exc = !von; rd = 64'(nvl); end
      else if (!ok) begin fin = 1; exc = 1; end
      else if (st == V_LAST) begin fin = 1; rd = mvxs ? (opf ? box(v[mp[vs2]][63:0], sew) : sx(v[mp[vs2]][63:0], sew)) : first ? (seen ? 64'(cnt) : '1) : 64'(cnt); end
      else if (st == V_REQ && m_done && m_exc && !(fof && n != 0)) begin fin = 1; exc = 1; memexc = 1; cause = m_cause; end
    end
    dirty = fin && !exc && !isst;
    vlw = (isset && fin && !exc) || (go && ismem && st == V_REQ && m_done && m_exc && fof && n != 0); vld = 64'(isset ? nvl : n);
  end
  task automatic put(input logic [8:0] l, input xlen_t x, input logic [2:0] e);
    for (int k = 0; k < 8; k++) if (k < (1 << e)) v[mp[l[8:4]]][{l[3:0] + 4'(k), 3'b0} +: 8] <= x[k*8 +: 8];
  endtask
  always_ff @(posedge clk)
    if (rst) begin
      vill <= 1; vt <= 0; vstart <= 0; vxrm <= 0; vxsat <= 0; run <= 0; st <= V_RUN;
      for (int k = 0; k < NVPR; k++) v[k] <= '0;
    end else begin
      if (cw) case (ca)
        12'h008: vstart <= cd[6:0];
        12'h009: vxsat <= cd[0];
        12'h00a: vxrm <= cd[1:0];
        12'h00f: begin vxsat <= cd[0]; vxrm <= cd[2:1]; end
        default: ;
      endcase
      for (int k = 0; k < NVW; k++) if (fw_v[k]) v[fw_p[k][VPL-1:0]] <= fw_d[k];
      if (cp_v) v[cp_d] <= v[mp[cp_r]];
      if (vtw) begin vt <= vtd; vill <= 0; end
      if (!go || fin) begin run <= 0; st <= V_RUN; ffl <= 0; end
      if (go && fin && !exc) begin
        vstart <= 0;
        if (isset) begin vill <= nill; vt <= nill ? 8'b0 : nt[7:0]; end
      end
      if (go && fin && memexc) vstart <= n7;
      if (go && !fin) begin
        if (!run) begin
          run <= 1; n <= 8'(vstart); cnt <= 0; seg <= 0; byt <= 0; seen <= 0; ffl <= 0; mbuf <= 0; acc <= get(loc(vs1, 8'd0, e1)); st <= V_RUN;
        end else case (st)
          V_RUN:
            if (over || mvxs) begin
              if (red && vl != 0) put({vd, 4'b0}, acc, ed);
              st <= V_LAST;
            end else if (isvc) begin st <= V_VC; dc <= 7'd3; end
            else if (ismem) begin if (mact) begin st <= V_REQ; mbuf <= 0; byt <= 0; prb <= 1; ixq <= zx(get(loc(vs2, n, 3'(mw))), 3'(mw)); end else n <= n + 1; end
            else if (fpu && act) begin st <= fdv ? V_FDIV : V_FP; dc <= 7'd5; end
            else if (isdiv && act) begin st <= V_DIV; dq <= na ? -as : au; dv <= nb ? -bs : bu; dr <= 0; dc <= 7'd64; end
            else begin
              n <= n + 1;
              if (cpop) begin if (act && v[mp[vs2]][n7]) cnt <= cnt + 1; end
              else if (first) begin if (act && v[mp[vs2]][n7]) begin seen <= 1; cnt <= n; st <= V_LAST; end end
              else if (red) begin if (act) acc <= r; end
              else if (mvsx) begin if (vl != 0) put({vd, 4'b0}, xs, sew); end
              else if (maskd) begin
                if (act || cmask) v[mp[vd]][n7] <= mr;
                if (act && (msbf | msof | msif) && v[mp[vs2]][n7]) seen <= 1;
              end else if (act && wr) begin
                put(loc(vd, wn, ed), r, ed); if (sat) vxsat <= 1;
                if (compr) cnt <= cnt + 1;
              end
              if (iota && act && v[mp[vs2]][n7]) cnt <= cnt + 1;
            end
          V_DIV:
            if (dc != 0) begin
              dc <= dc - 1;
              if (!dsub[64]) begin dr <= dsub[63:0]; dq <= {dq[62:0], 1'b1}; end else begin dr <= {dr[62:0], dq[63]}; dq <= {dq[62:0], 1'b0}; end
            end else begin put(loc(vd, n, ed), dres, ed); n <= n + 1; st <= V_RUN; end
          V_VC:
            if (dc == 0) begin
              v[mp[vd + vcr]] <= vcy[127:0]; if (eg256) v[mp[vd + vcr + 5'd1]] <= vcy[255:128];
              n <= n + (eg8 ? 8'd8 : 8'd4); st <= V_RUN;
            end else dc <= dc - 1;
          V_FP, V_FDIV:
            if (st == V_FP ? dc == 0 : fd_done) begin
              if (cmp) v[mp[vd]][n7] <= fres[0]; else if (red) acc <= fres; else put(loc(vd, n, ed), fres, ed);
              ffl <= ffl | ffe; n <= n + 1; st <= V_RUN;
            end else dc <= dc - 1;
          V_REQ:
            if (m_done) begin
              if (m_exc) st <= V_LAST;                   // fault-only-first: shorten the vector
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
