// csr.sv - M/S/U control and status registers and trap entry/return.  One access at a time, from commit.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module csr import ooo_pkg::*; (
  input  logic        clk, rst,
  input  logic        acc,               // perform the access (one cycle)
  input  logic [11:0] addr,
  input  logic [1:0]  op,                // 0 write, 1 set, 2 clear
  input  logic        wen,               // the instruction writes
  input  logic [63:0] wdata,
  output logic [63:0] rdata,
  output logic        illegal,
  input  logic        trap, trap_int,
  input  logic [3:0]  trap_cause,        // ecall arrives as 8 and gets the mode added here
  input  logic [63:0] trap_pc, trap_val,
  output logic [63:0] trap_vec,
  input  logic        mret, sret,
  output logic [63:0] ret_pc,
  output logic        mret_ill, sret_ill, wfi_ill, sfence_ill,
  output logic        cbi_ill, cbc_ill, cbz_ill,        // cbo.inval; cbo.clean and cbo.flush; cbo.zero
  input  logic [3:0]  ninstr,
  input  logic [4:0]  fp_fl,             // flags raised by the instructions committing now
  input  logic        fp_dirty,
  output logic [1:0]  fs,
  output logic [2:0]  frm,
  output logic [1:0]  vs,                // vector state; the vector CSRs themselves live in the vector unit
  input  logic        v_dirty,
  output logic        vcw,
  output logic [63:0] vcd,
  input  logic [63:0] vl, vtype,
  input  logic [6:0]  vstart,
  input  logic [1:0]  vxrm,
  input  logic        vxsat,
  output vctx_t       ictx, dctx,        // translation context for fetch and for data
  output logic [63:0] satp,
  output pmpcfg_t     pmpcfg,
  output pmpaddr_t    pmpaddr,           // as the grain makes them read and match
  output logic        satp_wr, satp_mch,  // satp written; its mode changes
  output logic [1:0]  prv,
  input  logic        mtip, msip, meip, seip,
  input  logic [63:0] mtime,
  output logic        irq,
  output logic [3:0]  irq_cause
);
  logic        mie_, mpie, sie_, spie, spp, mprv, sum, mxr, tvm, tw, tsr;
  logic [1:0]  mpp;
  logic [4:0]  fflags;
  logic [63:0] mtvec, stvec, mepc, sepc, mcause, scause, mtval, stval, mscratch, sscratch;
  logic [63:0] medeleg, mcycle, minstret, menvcfg;
  logic [11:0] mideleg, mie, mipsw;
  logic [31:0] mcounteren, scounteren, mcountinhibit;
  logic [53:0] pmpraw [16];
  logic [63:0] hpm [32], hpe [32];
  // Sstc: with menvcfg.STCE set, the S timer interrupt comes from stimecmp instead of software
  logic [63:0] stimecmp;
  logic        iskip;
  wire         stce = menvcfg[63];
  wire  [11:0] mip = (mipsw & {6'h3f, ~stce, 5'h1f}) | {meip, 1'b0, seip, 1'b0, mtip, 1'b0, stce && mtime >= stimecmp, 1'b0, msip, 3'b0};
  localparam logic [11:0] SINT = 12'h222;
  localparam logic [63:0] MISA = 64'h8000_0000_0034_112f;      // RV64 ABCDFIMSUV

  wire [63:0] mstatus = {fs == 2'd3 || vs == 2'd3, 26'b0, 1'b0, 4'b1010, 9'b0, tsr, tw, tvm, mxr, sum, mprv, 2'b0, fs, mpp, vs, spp, mpie, 1'b0, spie, 1'b0,
                         mie_, 1'b0, sie_, 1'b0};
  localparam logic [63:0] SMASK = 64'h8000_0003_000d_e762;

  logic [63:0] rv, nv, rmw;
  logic [7:0]  senvcfg;
  always_comb begin
    rv = '0; illegal = 0;
    unique case (addr) inside
      12'h001: begin rv = 64'(fflags); illegal = fs == 0; end
      12'h002: begin rv = 64'(frm); illegal = fs == 0; end
      12'h003: begin rv = 64'({frm, fflags}); illegal = fs == 0; end
      12'h008: begin rv = 64'(vstart); illegal = vs == 0; end
      12'h009: begin rv = 64'(vxsat); illegal = vs == 0; end
      12'h00a: begin rv = 64'(vxrm); illegal = vs == 0; end
      12'h00f: begin rv = 64'({vxrm, vxsat}); illegal = vs == 0; end
      12'hc20: begin rv = vl; illegal = vs == 0; end
      12'hc21: begin rv = vtype; illegal = vs == 0; end
      12'hc22: begin rv = 64'd16; illegal = vs == 0; end
      12'h100: rv = mstatus & SMASK;
      12'h104: rv = 64'(mie & mideleg);
      12'h105: rv = stvec;
      12'h106: rv = 64'(scounteren);
      12'h10a: rv = 64'(senvcfg);
      12'h140: rv = sscratch;
      12'h141: rv = sepc;
      12'h142: rv = scause;
      12'h143: rv = stval;
      12'h144: rv = 64'(mip & mideleg);
      12'h14d: begin rv = stimecmp; illegal = prv == 2'd1 && !(stce && mcounteren[1]); end
      12'h180: begin rv = satp; illegal = prv == 2'd1 && tvm; end
      12'h300: rv = mstatus;
      12'h301: rv = MISA;
      12'h302: rv = medeleg;
      12'h303: rv = 64'(mideleg);
      12'h304: rv = 64'(mie);
      12'h305: rv = mtvec;
      12'h306: rv = 64'(mcounteren);
      12'h30a: rv = menvcfg;
      12'h320: rv = 64'(mcountinhibit);
      [12'h323:12'h33f]: rv = hpe[addr[4:0]];
      12'h340: rv = mscratch;
      12'h341: rv = mepc;
      12'h342: rv = mcause;
      12'h343: rv = mtval;
      12'h344: rv = 64'(mip);
      12'h3a0: rv = pmpcfg[7:0];
      12'h3a2: rv = pmpcfg[15:8];
      [12'h3b0:12'h3bf]: rv = 64'(pmpaddr[addr[3:0]]);
      12'hb00: rv = mcycle;
      12'hb02: rv = minstret;
      [12'hb03:12'hb1f]: rv = hpm[addr[4:0]];
      [12'hc00:12'hc1f]: begin
        rv = addr[4:0] == 0 ? mcycle : addr[4:0] == 1 ? mtime : addr[4:0] == 2 ? minstret : hpm[addr[4:0]];
        if (prv != 2'd3 && !mcounteren[addr[4:0]]) illegal = 1;
        if (prv == 2'd0 && !scounteren[addr[4:0]]) illegal = 1;
      end
      [12'hf11:12'hf15]: rv = '0;
      default: illegal = 1;
    endcase
    if (addr[9:8] > prv) illegal = 1;
    if (addr[11:10] == 2'b11 && wen) illegal = 1;
    rmw = rv;
    if (addr == 12'h344) rmw[9] = mipsw[9];        // the external line reads as pending but is not written back
    nv = op == 0 ? wdata : op == 1 ? (rmw | wdata) : (rmw & ~wdata);
  end
  // PMP registers
  always_comb for (int i = 0; i < 16; i++) pmpaddr[i] = pmpcfg[i][4] ? {pmpraw[i][53:3], 3'b111} : {pmpraw[i][53:4], 4'b0};
  function automatic logic [7:0] pmpleg(input logic [7:0] o, input logic [7:0] n);     // legal value of a configuration write
    return o[7] ? o : {n[7], 2'b0, n[4:3] == 2'd2 ? o[4:3] : n[4:3], n[2], n[1] & n[0], n[0]};
  endfunction
  // translation context
  wire [1:0] dprv = mprv ? mpp : prv;
  wire [1:0] vm   = satp[61:60];
  assign ictx = '{satp[63] && prv != 2'd3, prv, 1'b0, 1'b0, vm, satp[59:44], menvcfg[62], menvcfg[61]};
  assign dctx = '{satp[63] && dprv != 2'd3, dprv, sum, mxr, vm, satp[59:44], menvcfg[62], menvcfg[61]};
  assign satp_wr = acc && wen && !illegal && addr == 12'h180;
  assign satp_mch = satp_wr && nv[63:60] != satp[63:60];
  assign rdata = rv;
  assign vcw = acc && wen && !illegal && addr inside {12'h008, 12'h009, 12'h00a, 12'h00f};
  assign vcd = nv;

  // interrupts: M-level first, then the S-level ones delegated to S
  wire [11:0] pend = mip & mie;
  wire [11:0] pm = pend & ~mideleg & {12{prv != 2'd3 || mie_}};
  wire [11:0] ps = pend &  mideleg & {12{prv == 2'd0 || (prv == 2'd1 && sie_)}};
  wire [11:0] pp = |pm ? pm : ps;
  assign irq = |pp;
  assign irq_cause = pp[11] ? 4'd11 : pp[3] ? 4'd3 : pp[7] ? 4'd7 : pp[9] ? 4'd9 : pp[1] ? 4'd1 : 4'd5;

  wire [3:0] cause = (!trap_int && trap_cause == 4'd8) ? 4'd8 + 4'(prv) : trap_cause;
  wire       to_s  = prv != 2'd3 && (trap_int ? mideleg[cause] : medeleg[cause]);
  wire [63:0] tv   = to_s ? stvec : mtvec;
  assign trap_vec  = {tv[63:2], 2'b0} + ((tv[0] && trap_int) ? 64'({cause, 2'b0}) : 64'd0);
  assign ret_pc    = mret ? mepc : sepc;
  assign mret_ill  = prv != 2'd3;
  assign sret_ill  = prv == 2'd0 || (prv == 2'd1 && tsr);
  assign wfi_ill   = prv == 2'd0 || (prv != 2'd3 && tw);
  assign cbi_ill   = (prv != 2'd3 && menvcfg[5:4] == 0) || (prv == 2'd0 && senvcfg[5:4] == 0);
  assign cbc_ill   = (prv != 2'd3 && !menvcfg[6]) || (prv == 2'd0 && !senvcfg[6]);
  assign cbz_ill   = (prv != 2'd3 && !menvcfg[7]) || (prv == 2'd0 && !senvcfg[7]);
  assign sfence_ill = prv == 2'd0 || (prv == 2'd1 && tvm);

  always_ff @(posedge clk)
    if (rst) begin
      prv <= 2'd3; {mie_, mpie, sie_, spie, spp, mprv, sum, mxr, tvm, tw, tsr} <= '0; mpp <= 0; fs <= 0; vs <= 0; fflags <= 0; frm <= 0;
      mtvec <= 0; stvec <= 0; mepc <= 0; sepc <= 0; mcause <= 0; scause <= 0; mtval <= 0; stval <= 0; mscratch <= 0; sscratch <= 0;
      medeleg <= 0; mideleg <= 0; mie <= 0; mipsw <= 0; mcycle <= 0; minstret <= 0; menvcfg <= 0; stimecmp <= '1; iskip <= 0;
      mcounteren <= 0; scounteren <= 0; mcountinhibit <= 0;
      pmpcfg <= '0; satp <= 0; senvcfg <= 0;
      for (int i = 0; i < 16; i++) pmpraw[i] <= 0;
      for (int i = 0; i < 32; i++) begin hpm[i] <= 0; hpe[i] <= 0; end
    end else begin
      if (!mcountinhibit[0]) mcycle <= mcycle + 1;
      if (!mcountinhibit[2]) minstret <= minstret + 64'(ninstr) - 64'(ninstr != 0 && iskip);
      // an instruction that writes minstret is not counted by it
      if (acc && wen && !illegal && addr == 12'hb02) iskip <= 1; else if (ninstr != 0) iskip <= 0;
      fflags <= fflags | fp_fl;
      if (fp_dirty) fs <= 2'd3;
      if (v_dirty || vcw) vs <= 2'd3;
      if (trap) begin
        if (to_s) begin
          sepc <= {trap_pc[63:1], 1'b0}; scause <= {trap_int, 59'b0, cause}; stval <= trap_val;
          spie <= sie_; sie_ <= 0; spp <= prv[0]; prv <= 2'd1;
        end else begin
          mepc <= {trap_pc[63:1], 1'b0}; mcause <= {trap_int, 59'b0, cause}; mtval <= trap_val;
          mpie <= mie_; mie_ <= 0; mpp <= prv; prv <= 2'd3;
        end
      end else if (mret) begin
        prv <= mpp; mie_ <= mpie; mpie <= 1; mpp <= 0; if (mpp != 2'd3) mprv <= 0;
      end else if (sret) begin
        prv <= {1'b0, spp}; sie_ <= spie; spie <= 1; spp <= 0; mprv <= 0;
      end else if (acc && wen && !illegal) begin
        unique case (addr) inside
          12'h001: begin fflags <= nv[4:0]; fs <= 2'd3; end
          12'h002: begin frm <= nv[2:0]; fs <= 2'd3; end
          12'h003: begin {frm, fflags} <= nv[7:0]; fs <= 2'd3; end
          12'h100: begin fs <= nv[14:13]; vs <= nv[10:9]; {mxr, sum} <= nv[19:18]; spp <= nv[8]; spie <= nv[5]; sie_ <= nv[1]; end
          12'h104: mie <= (mie & ~mideleg) | (nv[11:0] & mideleg);
          12'h105: stvec <= {nv[63:2], 1'b0, nv[0]};
          12'h106: scounteren <= nv[31:0];
          12'h10a: begin senvcfg <= nv[7:0] & 8'hf1; if (nv[5:4] == 2'd2) senvcfg[5:4] <= senvcfg[5:4]; end
          12'h140: sscratch <= nv;
          12'h141: sepc <= {nv[63:1], 1'b0};
          12'h142: scause <= nv;
          12'h143: stval <= nv;
          12'h144: mipsw[1] <= mideleg[1] ? nv[1] : mipsw[1];
          12'h14d: stimecmp <= nv;
          12'h300: begin
            fs <= nv[14:13]; vs <= nv[10:9];
            {tsr, tw, tvm, mxr, sum, mprv} <= nv[22:17]; if (nv[12:11] != 2'd2) mpp <= nv[12:11];
            spp <= nv[8]; mpie <= nv[7]; spie <= nv[5]; mie_ <= nv[3]; sie_ <= nv[1];
          end
          12'h302: medeleg <= nv & 64'hb3fe;
          12'h303: mideleg <= nv[11:0] & SINT;
          12'h304: mie <= nv[11:0] & 12'haaa;
          12'h305: mtvec <= {nv[63:2], 1'b0, nv[0]};
          12'h306: mcounteren <= nv[31:0];
          12'h30a: begin menvcfg <= nv & 64'he000_0000_0000_00f1; if (nv[5:4] == 2'd2) menvcfg[5:4] <= menvcfg[5:4]; end
          12'h320: mcountinhibit <= nv[31:0] & ~32'h2;
          [12'h323:12'h33f]: hpe[addr[4:0]] <= nv;
          12'h340: mscratch <= nv;
          12'h341: mepc <= {nv[63:1], 1'b0};
          12'h342: mcause <= nv;
          12'h343: mtval <= nv;
          12'h344: mipsw <= nv[11:0] & SINT;
          12'h180: if (nv[63:60] inside {4'd0, 4'd8, 4'd9, 4'd10}) satp <= nv;     // an unsupported mode changes nothing
          12'h3a0: for (int i = 0; i < 8; i++) pmpcfg[i] <= pmpleg(pmpcfg[i], nv[i*8 +: 8]);
          12'h3a2: for (int i = 0; i < 8; i++) pmpcfg[8+i] <= pmpleg(pmpcfg[8+i], nv[i*8 +: 8]);
          [12'h3b0:12'h3bf]: if (!pmpcfg[addr[3:0]][7] && !(addr[3:0] != 4'd15 && pmpcfg[addr[3:0] + 4'd1][7] && pmpcfg[addr[3:0] + 4'd1][4:3] == 2'd1))
            pmpraw[addr[3:0]] <= nv[53:0];
          12'hb00: mcycle <= nv;
          12'hb02: minstret <= nv;
          [12'hb03:12'hb1f]: hpm[addr[4:0]] <= nv;
          default: ;
        endcase
      end
    end
endmodule
