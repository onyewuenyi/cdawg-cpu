// vfred.sv - floating-point reductions, in element order, so the result does not depend on how a vector is split
// Four can be under way: they take turns in one adder of four stages, so each adds an element every four cycles.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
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
  logic yv;
  fp_arith_pipe f(.clk, .rst, .v(c[tn].b && c[tn].act != 0), .frm, .instr(fi), .a(box(c[t].acc, ed)), .b(c[t].w ? f2w(el, c[t].e[1]) : box(el, c[t].e)), .c('0), .y(fy), .fl(ff), .yv);
  fp_result: assert property (@(posedge clk) disable iff (rst) c[tn].f |-> yv);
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
