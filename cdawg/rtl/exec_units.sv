// exec_units.sv - integer ALU, 3-cycle multiplier and iterative divider
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module alu import ooo_pkg::*; (
  input  uop_t        u,
  input  logic [63:0] a, b,
  output logic [63:0] y,
  output logic        taken,
  output logic [63:0] tgt
);
  logic [63:0] x, z, sa, ra, r;
  logic [5:0]  sh;
  logic signed [63:0] ssx;
  logic [31:0] wsr;
  always_comb begin
    logic [6:0] n;
    x  = u.usepc ? u.pc : u.uw ? {32'b0, a[31:0]} : a;
    z  = u.useimm ? {{32{u.imm[31]}}, u.imm} : b;
    sh = u.w ? {1'b0, z[4:0]} : z[5:0];
    sa = u.w ? {32'b0, x[31:0]} : x;
    ra = u.w ? {x[31:0], x[31:0]} : x;
    ssx = u.w ? {{32{x[31]}}, x[31:0]} : x;
    wsr = '0;
    n = '0; r = '0;
    case (aluop_t'(u.op))
      A_ADD:    r = x + z;
      A_SUB:    r = x - z;
      A_SLL:    r = x << sh;
      A_SRL:    r = sa >> sh;
      A_SRA:    r = ssx >>> sh;
      A_SLT:    r = 64'($signed(x) < $signed(z));
      A_SLTU:   r = 64'(x < z);
      A_XOR:    r = x ^ z;
      A_OR:     r = x | z;
      A_AND:    r = x & z;
      A_LINK:   r = u.pc + (u.rvc ? 64'd2 : 64'd4);
      A_SH1ADD: r = {x[62:0], 1'b0} + z;
      A_SH2ADD: r = {x[61:0], 2'b0} + z;
      A_SH3ADD: r = {x[60:0], 3'b0} + z;
      A_ANDN:   r = x & ~z;
      A_ORN:    r = x | ~z;
      A_XNOR:   r = ~(x ^ z);
      A_CLZ:    begin n = u.w ? 7'd32 : 7'd64;
                  for (int i = 0; i < 64; i++) if (sa[i]) n = (u.w ? 7'd31 : 7'd63) - 7'(i);
                  r = 64'(n); end
      A_CTZ:    begin n = u.w ? 7'd32 : 7'd64;
                  for (int i = 63; i >= 0; i--) if (sa[i]) n = 7'(i);
                  r = 64'(n); end
      A_CPOP:   begin for (int i = 0; i < 64; i++) n = n + 7'(sa[i]); r = 64'(n); end
      A_MAX:    r = $signed(x) < $signed(z) ? z : x;
      A_MAXU:   r = x < z ? z : x;
      A_MIN:    r = $signed(x) < $signed(z) ? x : z;
      A_MINU:   r = x < z ? x : z;
      A_SEXTB:  r = {{56{x[7]}}, x[7:0]};
      A_SEXTH:  r = {{48{x[15]}}, x[15:0]};
      A_ZEXTH:  r = {48'b0, x[15:0]};
      A_ROL:    r = u.w ? 64'(32'({x[31:0], x[31:0]} >> (6'd32 - sh))) : (x << sh) | (x >> (7'd64 - {1'b0, sh}));
      A_ROR:    r = u.w ? (ra >> sh) : (x >> sh) | (x << (7'd64 - {1'b0, sh}));
      A_ORCB:   for (int i = 0; i < 8; i++) r[i*8 +: 8] = {8{|x[i*8 +: 8]}};
      A_REV8:   for (int i = 0; i < 8; i++) r[i*8 +: 8] = x[(7-i)*8 +: 8];
      A_BCLR:   r = x & ~(64'd1 << sh);
      A_BEXT:   r = 64'(x[sh]);
      A_BINV:   r = x ^ (64'd1 << sh);
      A_BSET:   r = x | (64'd1 << sh);
      A_CZEQZ:  r = z == 0 ? '0 : x;
      A_CZNEZ:  r = z != 0 ? '0 : x;
      A_VSET:   begin                                            // the smaller of the requested length and the longest one
                  logic signed [4:0] k; logic [7:0] m;
                  k = 5'sd4 - 5'(u.vt[5:3]) + 5'($signed(u.vt[2:0])); m = 8'd1 << k[3:0];
                  r = u.useimm ? z : x; if (r > 64'(m)) r = 64'(m); end
      default:  r = '0;
    endcase
    if (u.w && aluop_t'(u.op) != A_ZEXTH) r = {{32{r[31]}}, r[31:0]};

    taken = 0; tgt = u.pc + {{32{u.imm[31]}}, u.imm};
    if (u.op[3]) begin taken = 1; tgt = (a + {{32{u.imm[31]}}, u.imm}) & ~64'd1; end
    else case (u.op[2:0])
      3'b000: taken = a == b;
      3'b001: taken = a != b;
      3'b100: taken = $signed(a) <  $signed(b);
      3'b101: taken = $signed(a) >= $signed(b);
      3'b110: taken = a <  b;
      default: taken = a >= b;
    endcase
    y = (u.fu == FU_BR) ? u.pc + (u.rvc ? 64'd2 : 64'd4) : r;
  end
endmodule

module mulpipe import ooo_pkg::*; (           // result available in the third cycle
  input  logic        clk,
  input  logic [3:0]  op,
  input  logic        w,
  input  logic [63:0] a, b,
  output logic [63:0] y
);
  logic signed [64:0]  sa, sb;
  logic signed [129:0] p;
  logic [127:0]        c;
  logic [63:0]         r1, r2, r;
  always_comb begin
    sa = {(op == 4'(M_MULH) || op == 4'(M_MULHSU)) && a[63], a};
    sb = {(op == 4'(M_MULH)) && b[63], b};
    p  = sa * sb;
    c  = '0;
    if (op >= 4'(M_CLMUL)) for (int i = 0; i < 64; i++) if (b[i]) c ^= {64'b0, a} << i;
    case (mdop_t'(op))
      M_MUL:    r = w ? {{32{p[31]}}, p[31:0]} : p[63:0];
      M_CLMUL:  r = c[63:0];
      M_CLMULH: r = c[127:64];
      M_CLMULR: r = c[126:63];
      default:  r = p[127:64];
    endcase
  end
  always_ff @(posedge clk) begin r1 <= r; r2 <= r1; end
  assign y = r2;
endmodule

module divider import ooo_pkg::*; (            // 2 bits per cycle, skipping leading zeros of the dividend
  input  logic        clk, rst,
  input  logic        start, kill,
  input  logic [3:0]  op,
  input  logic        w,
  input  logic [63:0] a, b,
  output logic        busy,
  output logic        done,                    // result valid; held until ack
  input  logic        ack,
  output logic [63:0] y
);
  logic [63:0] q, d;
  logic [64:0] r;
  logic [6:0]  n;
  logic        negq, negr, rem, wq, run;
  wire sgn = !op[0];
  wire [63:0] ea = w ? {{32{sgn & a[31]}}, a[31:0]} : a;
  wire [63:0] eb = w ? {{32{sgn & b[31]}}, b[31:0]} : b;
  wire [63:0] ua = (sgn && ea[63]) ? -ea : ea;
  wire [63:0] ub = (sgn && eb[63]) ? -eb : eb;
  logic [6:0] lz;
  always_comb begin lz = 7'd64; for (int i = 0; i < 64; i++) if (ua[i]) lz = 7'd63 - 7'(i); end
  wire [6:0] skip = (ub == 0) ? 7'd0 : {lz[6:1], 1'b0};   // dividing by zero must produce all 64 ones
  assign busy = run || done;
  logic [63:0] res;
  always_comb begin
    res = rem ? (negr ? -r[63:0] : r[63:0]) : (negq ? -q : q);
    y = wq ? {{32{res[31]}}, res[31:0]} : res;
  end
  always_ff @(posedge clk)
    if (rst || kill) begin run <= 0; done <= 0; end
    else if (start) begin
      run <= 1; done <= 0; rem <= op[1]; wq <= w; d <= ub; n <= 7'd64 - skip;
      q <= ua << skip; r <= '0;
      negq <= sgn && (ea[63] ^ eb[63]) && eb != 0;        // divide by zero returns all ones, unnegated
      negr <= sgn && ea[63];
    end else if (run) begin
      if (n == 0) begin run <= 0; done <= 1; end
      else begin
        logic [64:0] t; logic [63:0] qq;
        t = r; qq = q;
        for (int k = 0; k < 2; k++) begin
          t = {t[63:0], qq[63]}; qq = {qq[62:0], 1'b0};
          if (t >= {1'b0, d}) begin t = t - {1'b0, d}; qq[0] = 1; end
        end
        r <= t; q <= qq; n <= n - 7'd2;
      end
    end else if (ack) done <= 0;
endmodule
