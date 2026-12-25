// vcrypto.sv - vector crypto: one element group (128 or 256 bits) per operation, fully pipelined
//   Zvkned (AES), Zvknha/b (SHA-2), Zvkg (GHASH), Zvksed (SM4), Zvksh (SM3)
// With GATE set, its registers are clocked only while an operation is in them: en says that one is at the inputs.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module vcrypto #(parameter bit GATE = 0, parameter int YW = 256) (   // YW: bits of the result that are kept
  input  logic         clk, en,
  input  logic [5:0]   f6,
  input  logic [4:0]   vs1f,                 // vs1 field: operation or round number
  input  logic         w64,                  // SHA-512
  input  logic [255:0] d, a, b,              // vd, vs2, vs1 groups
  output logic [255:0] y                     // three cycles later
);
  typedef logic [31:0] w_t;
  typedef logic [63:0] x_t;
  localparam logic [2047:0] SM4 = 2048'h4839cbd73e5fee79204ddc3aec7df01884c66ec509f1b9657e77960c4a976989b0b4e5b812d0742dbd7bcda58831c10ad85a101f415cd9117fbcddbb92af1b8d515b6c6d726aff032f8efdde4537dbd56f4e530dab2329c060ca66822ee2f61de3b18cf5303293ad551a349ba45daee0a11561f9cef2f7a3b538c740d28abfea9ec8c4a0e702364c5227d39f574600d4877821013b7c2225a2d158635e0e241e359d56704b0febf88bda6471b2816b68a84f85e6193c5983ba1773f3fca70747a63f8f75fa94df8095e808c9a91cb3e462accfed430b54337a98ef91f450429c99068649261344aac304be2a769a672b052cfb28c214b616b73de1ccfee990d6;
  function automatic w_t rol(input w_t x, input int n); return (x << n) | (x >> (32 - n)); endfunction
  function automatic w_t bsw(input w_t x); return {x[7:0], x[15:8], x[23:16], x[31:24]}; endfunction

  // ---- AES
  wire vs = f6[0];
  wire [127:0] st = d[127:0], key = a[127:0];
  logic [127:0] sf, si, srf, sri, mf, mi, irk;
  for (genvar i = 0; i < 16; i++) begin : sbox
    aessbox8    f(.a(st[8*i +: 8]), .y(sf[8*i +: 8]));
    aesinvsbox8 g(.a(sri[8*i +: 8]), .y(si[8*i +: 8]));
    // byte i is row i%4 of column i/4; row r moves by r columns
    localparam int C = i / 4, W = i % 4;
    assign srf[8*i +: 8] = sf[8*(4*((C + W) % 4) + W) +: 8];
    assign sri[8*i +: 8] = st[8*(4*((C + 4 - W) % 4) + W) +: 8];
  end
  assign irk = si ^ key;
  for (genvar i = 0; i < 4; i++) begin : mix
    aesmixcolumns32    f(.a(srf[32*i +: 32]), .y(mf[32*i +: 32]));
    aesinvmixcolumns32 g(.a(irk[32*i +: 32]), .y(mi[32*i +: 32]));
  end
  // key schedule
  logic [3:0]  rn, rc;
  w_t          ksb, ks0, rcon;
  logic [31:0] ksin;
  wire         kf2 = f6 == 6'h2a;
  always_comb begin
    rn = vs1f[3:0];
    if (kf2 ? (rn < 2 || rn > 14) : (rn == 0 || rn > 10)) rn[3] = !rn[3];
    rc = kf2 ? (rn >> 1) - 4'd1 : rn - 4'd1;
    ksin = (kf2 && rn[0]) ? a[127:96] : {a[103:96], a[127:104]};
  end
  for (genvar i = 0; i < 4; i++) begin : ks aessbox8 f(.a(ksin[8*i +: 8]), .y(ksb[8*i +: 8])); end
  rconlut32 rl(.rd(rc), .rcon);
  logic [127:0] kb, ky;
  always_comb begin
    kb  = kf2 ? d[127:0] : a[127:0];
    ks0 = ksb ^ ((kf2 && rn[0]) ? 32'b0 : rcon) ^ kb[31:0];
    ky[31:0] = ks0; ky[63:32] = ks0 ^ kb[63:32]; ky[95:64] = ky[63:32] ^ kb[95:64]; ky[127:96] = ky[95:64] ^ kb[127:96];
  end

  // ---- SHA-2.  64-bit arithmetic serves both sizes; 32-bit words use the low half.
  function automatic x_t rr(input x_t x, input int n, input logic l);
    return l ? (x >> n) | (x << (64 - n)) : 64'((x[31:0] >> n) | (x[31:0] << (32 - n)));
  endfunction
  function automatic x_t sg0(input x_t x, input logic l); return l ? rr(x,1,1) ^ rr(x,8,1) ^ (x >> 7) : rr(x,7,0) ^ rr(x,18,0) ^ 64'(x[31:0] >> 3); endfunction
  function automatic x_t sg1(input x_t x, input logic l); return l ? rr(x,19,1) ^ rr(x,61,1) ^ (x >> 6) : rr(x,17,0) ^ rr(x,19,0) ^ 64'(x[31:0] >> 10); endfunction
  function automatic x_t sm0(input x_t x, input logic l); return l ? rr(x,28,1) ^ rr(x,34,1) ^ rr(x,39,1) : rr(x,2,0) ^ rr(x,13,0) ^ rr(x,22,0); endfunction
  function automatic x_t sm1(input x_t x, input logic l); return l ? rr(x,14,1) ^ rr(x,18,1) ^ rr(x,41,1) : rr(x,6,0) ^ rr(x,11,0) ^ rr(x,25,0); endfunction
  function automatic x_t el(input logic [255:0] g, input int k, input logic l); return l ? g[64*k +: 64] : 64'(g[32*k +: 32]); endfunction
  function automatic x_t lo(input x_t x, input logic l); return l ? x : 64'(x[31:0]); endfunction
  x_t sw [20];
  x_t sa [8], sn [8];                        // a..h
  x_t so [4];
  logic [255:0] shay;
  always_comb begin
    for (int k = 0; k < 20; k++) sw[k] = '0;
    for (int k = 0; k < 4; k++) sw[k] = el(d, k, w64);
    sw[4] = el(a, 0, w64); for (int k = 1; k < 4; k++) sw[8+k] = el(a, k, w64);
    for (int k = 0; k < 4; k++) sw[12+k] = el(b, k, w64);
    sw[16] = lo(sg1(sw[14], w64) + sw[9]  + sg0(sw[1], w64) + sw[0], w64);
    sw[17] = lo(sg1(sw[15], w64) + sw[10] + sg0(sw[2], w64) + sw[1], w64);
    sw[18] = lo(sg1(sw[16], w64) + sw[11] + sg0(sw[3], w64) + sw[2], w64);
    sw[19] = lo(sg1(sw[17], w64) + sw[12] + sg0(sw[4], w64) + sw[3], w64);
    sa[5] = el(a, 0, w64); sa[4] = el(a, 1, w64); sa[1] = el(a, 2, w64); sa[0] = el(a, 3, w64);
    sa[7] = el(d, 0, w64); sa[6] = el(d, 1, w64); sa[3] = el(d, 2, w64); sa[2] = el(d, 3, w64);
    for (int r = 0; r < 2; r++) begin
      x_t t1, t2;
      t1 = sa[7] + sm1(sa[4], w64) + ((sa[4] & sa[5]) ^ (~sa[4] & sa[6])) + el(b, f6[0] ? r : r + 2, w64);
      t2 = sm0(sa[0], w64) + ((sa[0] & sa[1]) ^ (sa[0] & sa[2]) ^ (sa[1] & sa[2]));
      sn = sa;
      sa[7] = sn[6]; sa[6] = sn[5]; sa[5] = sn[4]; sa[4] = lo(sn[3] + t1, w64);
      sa[3] = sn[2]; sa[2] = sn[1]; sa[1] = sn[0]; sa[0] = lo(t1 + t2, w64);
    end
    for (int k = 0; k < 4; k++) so[k] = sw[16+k];
    if (f6[1]) begin so[0] = sa[5]; so[1] = sa[4]; so[2] = sa[1]; so[3] = sa[0]; end
    shay = w64 ? {so[3], so[2], so[1], so[0]} : {128'b0, so[3][31:0], so[2][31:0], so[1][31:0], so[0][31:0]};
  end

  // ---- GHASH: product of two bit-reflected 128-bit polynomials
  logic [127:0] gs, gh, gz;
  function automatic logic [127:0] br8(input logic [127:0] x); for (int k = 0; k < 128; k++) br8[k] = x[(k / 8) * 8 + 7 - k % 8]; endfunction
  always_comb begin
    gs = br8(d[127:0] ^ (f6 == 6'h2c ? b[127:0] : 128'b0)); gh = br8(a[127:0]); gz = '0;
    for (int k = 0; k < 128; k++) begin
      if (gs[k]) gz = gz ^ gh;
      gh = {gh[126:0], 1'b0} ^ (gh[127] ? 128'h87 : 128'h0);
    end
    gz = br8(gz);
  end

  // ---- SM4: four rounds of the cipher or of its key schedule
  function automatic w_t s4(input w_t x); for (int k = 0; k < 4; k++) s4[8*k +: 8] = SM4[8 * x[8*k +: 8] +: 8]; endfunction
  function automatic w_t ck(input logic [4:0] n); for (int k = 0; k < 4; k++) ck[31 - 8*k -: 8] = 8'((32'(n) * 4 + k) * 7); endfunction
  w_t x4 [8];
  always_comb begin
    logic k; w_t t;
    k = f6 == 6'h21;
    for (int j = 0; j < 4; j++) x4[j] = k ? a[32*j +: 32] : d[32*j +: 32];
    for (int j = 0; j < 4; j++) begin
      t = s4(x4[j+1] ^ x4[j+2] ^ x4[j+3] ^ (k ? ck({vs1f[2:0], 2'(j)}) : a[32*j +: 32]));
      x4[j+4] = x4[j] ^ t ^ (k ? rol(t, 13) ^ rol(t, 23) : rol(t, 2) ^ rol(t, 10) ^ rol(t, 18) ^ rol(t, 24));
    end
  end

  // ---- SM3
  function automatic w_t p1(input w_t x); return x ^ rol(x, 15) ^ rol(x, 23); endfunction
  function automatic logic [255:0] sm3r(input logic [255:0] h, input w_t w, input w_t x, input logic [5:0] j);
    w_t A, B, C, D, E, F, G, H, tj, s1, s2, t1, t2, o; logic lo16;
    {H, G, F, E, D, C, B, A} = h; lo16 = j < 16;
    tj = lo16 ? 32'h79cc4519 : 32'h7a879d8a; tj = (tj << j[4:0]) | (tj >> (6'd32 - 6'(j[4:0])));
    o = rol(A, 12) + E + tj; s1 = rol(o, 7); s2 = s1 ^ rol(A, 12);
    t1 = (lo16 ? A ^ B ^ C : (A & B) | (A & C) | (B & C)) + D + s2 + x;
    t2 = (lo16 ? E ^ F ^ G : (E & F) | (~E & G)) + H + s1 + w;
    return {G, rol(F, 19), E, t2 ^ rol(t2, 9) ^ rol(t2, 17), C, rol(B, 9), A, t1};
  endfunction
  w_t m3 [24];
  logic [255:0] h0, h1, h2, sm3e, sm3c;
  w_t w3 [8];
  always_comb begin
    for (int k = 0; k < 8; k++) begin m3[k] = bsw(b[32*k +: 32]); m3[k+8] = bsw(a[32*k +: 32]); w3[k] = bsw(a[32*k +: 32]); h0[32*k +: 32] = bsw(d[32*k +: 32]); end
    for (int k = 16; k < 24; k++) m3[k] = p1(m3[k-16] ^ m3[k-9] ^ rol(m3[k-3], 15)) ^ rol(m3[k-13], 7) ^ m3[k-6];
    for (int k = 0; k < 8; k++) sm3e[32*k +: 32] = bsw(m3[16+k]);
    h1 = sm3r(h0, w3[0], w3[0] ^ w3[4], {vs1f, 1'b0});
    h2 = sm3r(h1, w3[1], w3[1] ^ w3[5], {vs1f, 1'b1});
    for (int k = 0; k < 4; k++) begin sm3c[64*k +: 32] = bsw(h2[64*k +: 32]); sm3c[64*k+32 +: 32] = bsw(h1[64*k +: 32]); end
  end

  // ---- select, then registers that synthesis can move into the logic above.  They share one enable so that it still can.
  logic [255:0] r;
  always_comb begin
    r = '0;
    case (f6)
      6'h20: r = sm3e;
      6'h2b: r = sm3c;
      6'h21: r[127:0] = {x4[7], x4[6], x4[5], x4[4]};
      6'h22, 6'h2a: r[127:0] = ky;
      6'h2c: r[127:0] = gz;
      6'h2d, 6'h2e, 6'h2f: r = shay;
      default: case (vs1f)
        5'd0:  r[127:0] = mi;
        5'd1:  r[127:0] = irk;
        5'd2:  r[127:0] = mf ^ key;
        5'd3:  r[127:0] = srf ^ key;
        5'd7:  r[127:0] = st ^ key;
        5'd16: r[127:0] = {x4[7], x4[6], x4[5], x4[4]};
        default: r[127:0] = gz;
      endcase
    endcase
  end
  typedef struct packed {logic [YW-1:0] r1, r2, y;} st_t;
  st_t  n, q;
  logic go;                                  // an operation is somewhere in them
  if (GATE) begin : g
    logic e1, e2;                            // in the second, third stage
    always_ff @(posedge clk) begin e1 <= en; e2 <= e1; end
    assign go = en | e1 | e2;
  end else begin : ng
    assign go = 1;
  end
  always_comb begin n.r1 = r[YW-1:0]; n.r2 = q.r1; n.y = q.r2; end
  gated_regs #(.T(st_t), .GATE(GATE)) regs(.clk, .en(go), .d(n), .q(q));
  assign y = 256'(q.y);
endmodule
