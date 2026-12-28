// decode_stage.sv - decodes a group of instructions and splits vector instructions into 128-bit operations
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module decode_stage import ooo_pkg::*; (
  input  logic            clk, rst, flush,
  input  logic [8:0]      vt_rec,              // {vill, vtype} to go on with after a flush
  input  fbe_t [DW-1:0]   ibo,
  input  logic [DW-1:0]   ibv,
  output logic [DWL-1:0]  ibpop,
  input  logic [1:0]      fs, vs,
  input  logic [2:0]      frm,
  input  logic [6:0]      vstart,
  input  logic            dot_en, vund,
  input  logic            vser,                // run the oldest vector instruction serially
  input  logic            solo,                // no pairs of stores: one that faulted is done again one by one
  input  logic            ren_go,              // rename takes the group
  output logic [DW-1:0]   dqv,
  output uop_t [DW-1:0]   dq,
  output need_t           need                 // what the group takes at most
);
  uop_t [DW-1:0]  du;
  logic           dec_go;
  for (genvar i = 0; i < DW; i++) begin : dec
    logic [31:0] x, xe; logic ill, ille;
    wire cmop = ibo[i].rvc && (ibo[i].instr[15:0] & 16'hf8ff) == 16'h6081;           // c.mop.n does nothing
    rvcexp exp(.i(ibo[i].instr), .o(xe), .ill(ille));
    assign x = cmop ? 32'h13 : xe; assign ill = ille && !cmop;
    decoder d(.f(ibo[i]), .i(x), .ill, .fs, .frm, .u(du[i]));
  end
  assign dec_go = !(|dqv) || ren_go;

  // Vector instructions are split into 128-bit operations here.  vtype is followed in program order at decode;
  // vsetvl with a register, and anything else the pipes cannot do, goes to the serial unit at the head of the ROB.
  logic [8:0]          dvt, dvt_n;                     // {vill, vtype}: at decode, next
  logic [8:0]          vtc [DW+1];
  logic [2:0]          csub, csub_n;                   // operations of the oldest instruction already sent on
  uop_t                vb [DW];
  logic                vf [DW], vset [DW], vd0 [DW], vrd1 [DW], vk2 [DW];
  logic [3:0]          vn [DW];
  logic [1:0]          vhd [DW], vh1 [DW], vh2 [DW];
  assign vtc[0] = dvt;
  for (genvar i = 0; i < DW; i++) begin : vdc
    logic [7:0] vto;
    vdec vd(.u(du[i]), .vt(vtc[i][7:0]), .vill(vtc[i][8]), .von(vs != 0), .fon(fs != 0), .don(dot_en), .slow(vser || vstart != 0), .und(vund), .frm, .fast(vf[i]), .n(vn[i]),
            .vto, .b(vb[i]), .hd(vhd[i]), .h1(vh1[i]), .h2(vh2[i]), .d0(vd0[i]), .rd1(vrd1[i]), .isset(vset[i]), .k2(vk2[i]));
    assign vtc[i+1] = vf[i] && vset[i] ? {1'b0, vto} : vtc[i];
  end
  uop_t [DW-1:0]  cu;
  logic [DW-1:0]  cuv;
  always_comb begin
    logic [DWL-1:0] ci; logic [2:0] ck; logic stop;
    ci = 0; ck = csub; stop = 0; cu = du; cuv = '0; dvt_n = dvt;
    for (int q = 0; q < DW; q++)
      if (!stop && ci < DWL'(DW) && ibv[ci]) begin
        uop_t r;
        cuv[q] = 1;
        r = vf[ci] ? vb[ci] : du[ci];
        r.vt = vtc[ci+1][7:0]; r.vill = vtc[ci+1][8]; r.vset = vf[ci] && vset[ci];
        dvt_n = vtc[ci+1];
        if (vf[ci]) begin
          r.vk = ck; r.first = ck == 0; r.last = 4'(ck) + 4'd1 == vn[ci];
          if (vset[ci]) begin if (!r.last || !du[ci].rdv) r.rd = areg_t'(AVL); end
          else begin
            if (r.vlst) r.imm = 32'(ck) << 4;
            if (r.rd[6]) r.rd = r.rd + (vd0[ci] ? 7'd0 : 7'(ck >> vhd[ci]));
            if (r.rs2[6] && !vk2[ci]) r.rs2 = r.rs2 + 7'(ck >> vh2[ci]);
            if (r.rs1[6]) r.rs1 = vrd1[ci] && ck != 0 ? r.rd : r.rs1 + (vrd1[ci] ? 7'd0 : 7'(ck >> vh1[ci]));
            if (r.rdv && r.rd[6] && !r.vnold) r.rs3 = r.rd;
          end
        end
        cu[q] = r;
        if (r.last) begin ci = ci + 1; ck = 0; end else ck = ck + 1;
        if (r.fu == FU_SYS && sysop_t'(r.op[4:0]) == S_VEC) stop = 1;       // what follows waits for it at rename
      end
    ibpop = dec_go ? ci : '0; csub_n = ck;
  end
  always_ff @(posedge clk)
    if (rst) begin csub <= 0; dvt <= 9'h100; end
    else if (flush) begin csub <= 0; dvt <= vt_rec; end
    else if (dec_go) begin csub <= csub_n; dvt <= dvt_n; end
  // two neighbouring stores of one size from one base register, to places next to each other, are a pair (stpair_t)
  uop_t [DW-1:0]  cp;
  always_comb begin
    logic nd2;                                 // this one is the second of a pair
    cp = cu; nd2 = 0;
    for (int q = 0; q < DW - 1; q++) begin
      logic [31:0] d;
      d = cu[q+1].imm - cu[q].imm;
      nd2 = !nd2 && !solo && cuv[q] && cuv[q+1] && cu[q].fu == FU_ST && cu[q+1].fu == FU_ST && !cu[q].isv && !cu[q+1].isv
            && cu[q].rs1 == cu[q+1].rs1 && cu[q].msize == cu[q+1].msize && (d[31] ? -d : d) == 32'd1 << cu[q].msize;
      if (nd2) begin
        cp[q].pr = d[31] ? SP_DN : SP_UP; cp[q+1].pr = SP_2ND;
        if (d[31]) cp[q].imm = cu[q+1].imm;    // the lower address is computed
      end
    end
  end
  need_t          nd;
  always_comb begin
    logic [DWL:0] n;                           // that do not end a group of the reorder buffer
    nd = '0; n = (DWL+1)'((1 << GSL) - 1);
    for (int i = 0; i < DW; i++) if (cuv[i]) begin
      if (ender(cu[i])) nd.gr += 1; else n += 1;
      nd.br += DWL'(cu[i].fu == FU_BR); nd.ld += DWL'(cu[i].fu == FU_LD); nd.st += DWL'(cu[i].fu == FU_ST);
      nd.me += DWL'(cp[i].fu inside {FU_LD, FU_ST} && cp[i].pr != SP_2ND);
      nd.in += DWL'(cu[i].fu inside {FU_ALU, FU_BR, FU_MUL, FU_DIV}); nd.fp += DWL'(cu[i].fu inside {FU_FP, FU_FDIV}); nd.ve += DWL'(cu[i].fu == FU_V);
      nd.xr += DWL'(cu[i].rdv && !isvr(cu[i].rd)); nd.vr += DWL'(cu[i].rdv && isvr(cu[i].rd));
    end
    nd.gr += DWL'(n >> GSL);
  end
  always_ff @(posedge clk)
    if (rst || flush) dqv <= '0;
    else if (dec_go) begin dqv <= cuv; dq <= cp; need <= nd; end
endmodule
