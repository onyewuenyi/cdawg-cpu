// csr.sv - M/HS/U and guest (VS/VU) control and status registers and trap entry/return.  One access at a time, from commit.
// For every *_ill output, the matching *_vir says that the fault is a virtual-instruction exception.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module csr import ooo_pkg::*; (
  input  logic        clk, rst,
  input  logic        acc,               // perform the access (one cycle)
  input  logic [11:0] addr,
  input  logic [1:0]  op,                // 0 write, 1 set, 2 clear
  input  logic        wen,               // the instruction writes
  input  logic [63:0] wdata,
  output logic [63:0] rdata,
  output logic        illegal, virtual_,
  input  logic        trap, trap_int,
  input  logic [4:0]  trap_cause,        // ecall arrives as 8 and gets the mode added here
  input  logic [63:0] trap_pc, trap_val, trap_val2, trap_inst,
  input  logic        trap_gva,          // trap_val is a guest virtual address
  output logic [63:0] trap_vec,
  input  logic        mret, sret,
  output logic [63:0] ret_pc,
  output logic        mret_ill, sret_ill, wfi_ill, sfence_ill, sinval_ill, hfence_ill, gfence_ill, hlv_ill,
  output logic        sret_vir, wfi_vir, sfence_vir, sinval_vir, cbi_vir, cbc_vir, cbz_vir,
  output logic        cbi_ill, cbc_ill, cbz_ill,        // cbo.inval; cbo.clean and cbo.flush; cbo.zero
  input  logic [NHEV-1:0][3:0] hev,      // events this cycle, for the performance counters
  input  logic [3:0]  ninstr,
  input  logic [4:0]  fp_fl,             // flags raised by the instructions committing now
  input  logic        fp_dirty,
  output logic [1:0]  fs,
  output logic [2:0]  frm,
  output logic [1:0]  vs,                // vector state; the vector CSRs themselves live in the vector unit
  output logic        dot_en,            // custom CSR 0x7c0, bit 0: the draft dot-product instructions exist; off after reset
  input  logic        v_dirty,
  output logic        vcw,
  output logic [63:0] vcd,
  input  logic [63:0] vl, vtype,
  input  logic [6:0]  vstart,
  input  logic [1:0]  vxrm,
  input  logic        vxsat,
  output vctx_t       ictx, dctx, hctx,  // translation context for fetch, for data, and for hypervisor loads and stores
  output logic [63:0] satp, vsatp, hgatp,
  output logic        virt,
  output pmpcfg_t     pmpcfg,
  output pmpaddr_t    pmpaddr,           // as the grain makes them read and match
  output logic        satp_wr, satp_mch,  // a root register written; its mode changes
  output logic [1:0]  prv,
  input  logic        mtip, msip, meip, seip,
  input  logic [63:0] mtime,
  input  logic [HTL-1:0] hartid,
  output logic        irq,
  output logic [3:0]  irq_cause
);
  logic        mie_, mpie, sie_, spie, spp, mprv, sum, mxr, tvm, tw, tsr, mpv, gva;
  logic [1:0]  mpp, fsm, vsm;            // fs and vs as M and HS see them
  logic [4:0]  fflags;
  logic [63:0] mtvec, stvec, mepc, sepc, mcause, scause, mtval, stval, mscratch, sscratch;
  logic [63:0] medeleg, mcycle, minstret, menvcfg;
  logic [13:0] mideleg, mie, mipsw;
  logic [31:0] mcounteren, scounteren, mcountinhibit;
  logic [53:0] pmpraw [16];
  logic [63:0] hpm [32], hpe [32];
  // guest registers
  logic        v_sie, v_spie, v_spp, v_sum, v_mxr;
  logic [1:0]  v_fs, v_vs;
  logic [63:0] vstvec, vsepc, vscause, vstval, vsscratch, vstimecmp;
  // hypervisor registers
  logic        vtsr, vtw, vtvm, hu, spvp, spv, hgva;
  logic [63:0] hedeleg, htimedelta, henvraw, htval, htinst, mtval2, mtinst;
  logic [13:0] hideleg, hvip;
  logic [31:0] hcounteren;
  // pointer masking for M, for U loads with hlv, and (with bits 33:32 of each envcfg) for the rest
  logic [1:0]  mpmm, hupmm, spmm;
  // state enables: bit 63 of all four, and bit 62 (envcfg) of the first.  No others exist, so the sstateen registers are zero.
  logic [3:0]  mse, hse;
  logic        msenv, hsenv;
  wire         ofi = mipsw[13];             // a counter overflowed
  // Sstc: with menvcfg.STCE set, the S timer interrupt comes from stimecmp instead of software
  logic [63:0] stimecmp;
  logic        iskip;
  wire         stce = menvcfg[63];
  wire  [63:0] henvcfg = henvraw & {menvcfg[63:61], 61'h1fff_ffff_ffff_ffff};
  wire         vtip = hvip[6] || (henvcfg[63] && mtime + htimedelta >= vstimecmp);
  // 11 MEI, 10 VSEI, 9 SEI, 7 MTI, 6 VSTI, 5 STI, 3 MSI, 2 VSSI, 1 SSI
  wire  [13:0] mip = {ofi, 1'b0, meip, hvip[10], mipsw[9] | seip, 1'b0, mtip, vtip, stce ? mtime >= stimecmp : mipsw[5], 1'b0, msip, mipsw[2:1], 1'b0};
  localparam logic [13:0] SINT = 14'h2222, VINT = 14'h444;
  localparam logic [63:0] MISA = 64'h8000_0000_0034_11af;      // RV64 ABCDFHIMSUV
  wire  [13:0] hidel = hideleg & mideleg;

  assign fs = virt && v_fs == 0 ? 2'd0 : fsm;
  assign vs = virt && v_vs == 0 ? 2'd0 : vsm;
  wire [63:0] mstatus = {fsm == 2'd3 || vsm == 2'd3, 23'b0, mpv, gva, 2'b0, 4'b1010, 9'b0, tsr, tw, tvm, mxr, sum, mprv, 2'b0, fsm, mpp, vsm, spp, mpie, 1'b0, spie, 1'b0,
                         mie_, 1'b0, sie_, 1'b0};
  wire [63:0] vsstatus = {v_fs == 2'd3 || v_vs == 2'd3, 29'b0, 2'b10, 12'b0, v_mxr, v_sum, 3'b0, v_fs, 2'b0, v_vs, v_spp, 2'b0, v_spie, 3'b0, v_sie, 1'b0};
  wire [63:0] hstatus = {14'b0, hupmm, 14'b0, 2'b10, 9'b0, vtsr, vtw, vtvm, 10'b0, hu, spvp, spv, hgva, 6'b0};
  localparam logic [63:0] SMASK = 64'h8000_0003_000d_e762;

  logic [63:0] rv, nv, rmw;
  logic [7:0]  senvcfg;
  logic [11:0] ra;                       // the register meant: a guest's s registers are the vs ones
  assign ra = virt && addr inside {12'h100, 12'h104, 12'h105, [12'h140:12'h144], 12'h14d, 12'h180} ? {addr[11:10], 2'b10, addr[7:0]} : addr;
  wire  [1:0]  lev = prv == 2'd3 ? 2'd3 : virt ? {1'b0, prv[0]} : {prv[0], 1'b0};               // what the address may ask for
  always_comb begin
    logic no, noh, always_v;                                                                  // refused here; refused in HS mode too
    rv = '0; no = 0; noh = 0; always_v = 0;
    unique case (ra) inside
      12'h001: begin rv = 64'(fflags); noh = fs == 0; end
      12'h002: begin rv = 64'(frm); noh = fs == 0; end
      12'h003: begin rv = 64'({frm, fflags}); noh = fs == 0; end
      12'h008: begin rv = 64'(vstart); noh = vs == 0; end
      12'h009: begin rv = 64'(vxsat); noh = vs == 0; end
      12'h00a: begin rv = 64'(vxrm); noh = vs == 0; end
      12'h00f: begin rv = 64'({vxrm, vxsat}); noh = vs == 0; end
      12'hc20: begin rv = vl; noh = vs == 0; end
      12'hc21: begin rv = vtype; noh = vs == 0; end
      12'hc22: begin rv = 64'd16; noh = vs == 0; end
      12'h100: rv = mstatus & SMASK;
      12'h104: rv = 64'(mie & mideleg & SINT);
      12'h105: rv = stvec;
      12'h106: rv = 64'(scounteren);
      12'h10a: begin rv = 64'({spmm, 24'b0, senvcfg}); noh = prv != 2'd3 && !msenv; no = virt && !hsenv; end
      [12'h10c:12'h10f]: begin noh = prv != 2'd3 && !mse[addr[1:0]]; no = virt && !hse[addr[1:0]]; end
      12'h140: rv = sscratch;
      12'h141: rv = sepc;
      12'h142: rv = scause;
      12'h143: rv = stval;
      12'h144: rv = 64'(mip & mideleg & SINT);
      12'h14d: begin rv = stimecmp; no = prv == 2'd1 && !(stce && mcounteren[1]); noh = no; end
      12'h180: begin rv = satp; no = prv == 2'd1 && tvm; noh = no; end
      12'h200: rv = vsstatus;
      12'h204: rv = 64'(mie & hidel & VINT) >> 1;
      12'h205: rv = vstvec;
      12'h240: rv = vsscratch;
      12'h241: rv = vsepc;
      12'h242: rv = vscause;
      12'h243: rv = vstval;
      12'h244: rv = 64'(mip & hidel & VINT) >> 1;
      12'h24d: begin rv = vstimecmp; noh = prv != 2'd3 && !(stce && mcounteren[1]); no = noh || (virt && !(hcounteren[1] && henvcfg[63])); end
      12'h280: begin rv = vsatp; no = virt && vtvm; always_v = 1; end
      12'h300: rv = mstatus;
      12'h301: rv = MISA;
      12'h302: rv = medeleg;
      12'h303: rv = 64'(mideleg);
      12'h304: rv = 64'(mie);
      12'h305: rv = mtvec;
      12'h306: rv = 64'(mcounteren);
      12'h30a: rv = menvcfg;
      [12'h30c:12'h30f]: rv = {mse[addr[1:0]], msenv && addr[1:0] == 0, 62'b0};
      12'h320: rv = 64'(mcountinhibit);
      [12'h323:12'h33f]: rv = hpe[addr[4:0]];
      12'h340: rv = mscratch;
      12'h341: rv = mepc;
      12'h342: rv = mcause;
      12'h343: rv = mtval;
      12'h344: rv = 64'(mip);
      12'h34a: rv = mtinst;
      12'h34b: rv = mtval2;
      12'h3a0: rv = pmpcfg[7:0];
      12'h3a2: rv = pmpcfg[15:8];
      [12'h3b0:12'h3bf]: rv = 64'(pmpaddr[addr[3:0]]);
      12'h600: rv = hstatus;
      12'h602: rv = hedeleg;
      12'h603: rv = 64'(hidel);
      12'h604: rv = 64'(mie & VINT);
      12'h605: rv = htimedelta;
      12'h606: rv = 64'(hcounteren);
      12'h607, 12'he12: rv = '0;                                       // no guest external interrupts
      12'h60a: begin rv = henvcfg; noh = prv != 2'd3 && !msenv; end
      [12'h60c:12'h60f]: begin rv = {hse[addr[1:0]] && mse[addr[1:0]], hsenv && msenv && addr[1:0] == 0, 62'b0}; noh = prv != 2'd3 && !mse[addr[1:0]]; end
      12'h747: rv = {30'b0, mpmm, 32'b0};
      12'h7c0: rv = 64'(dot_en);
      12'hda0: begin
        for (int i = 3; i < 32; i++) rv[i] = hpe[i][63];
        if (prv != 2'd3) rv[31:0] &= mcounteren;
        if (virt) rv[31:0] &= hcounteren;
      end
      12'h643: rv = htval;
      12'h644: rv = 64'(mip & VINT);
      12'h645: rv = 64'({hvip[10], 3'b0, hvip[6], 3'b0, mipsw[2], 2'b0});
      12'h64a: rv = htinst;
      12'h680: begin rv = hgatp; no = prv == 2'd1 && tvm; always_v = 1; end
      12'hb00: rv = mcycle;
      12'hb02: rv = minstret;
      [12'hb03:12'hb1f]: rv = hpm[addr[4:0]];
      [12'hc00:12'hc1f]: begin
        rv = addr[4:0] == 0 ? mcycle : addr[4:0] == 1 ? mtime + (virt ? htimedelta : '0) : addr[4:0] == 2 ? minstret : hpm[addr[4:0]];
        noh = prv != 2'd3 && !mcounteren[addr[4:0]];
        no = (virt && !hcounteren[addr[4:0]]) || (prv == 2'd0 && !scounteren[addr[4:0]]);
      end
      12'hf14: rv = 64'(hartid);
      [12'hf11:12'hf13], 12'hf15: rv = '0;
      default: noh = 1;
    endcase
    if (addr[11:10] == 2'b11 && wen) begin noh = 1; always_v = 0; end
    if (addr[9:8] == 2'd3) begin noh = noh || prv != 2'd3; always_v = 0; end
    illegal = no || noh || addr[9:8] > lev;
    virtual_ = virt && (!noh || always_v);                             // HS mode could have made the access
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
  function automatic vctx_t mkctx(input logic v, input logic [1:0] p);
    vctx_t c;
    c.v = v; c.prv = p;
    c.vs = p != 2'd3 && (v ? vsatp[63] : satp[63]); c.gs = p != 2'd3 && v && hgatp[63]; c.on = c.vs || c.gs;
    c.gmxr = mxr; c.mxr = mxr || (v && v_mxr); c.sum = v ? v_sum : sum;
    c.mode = v ? vsatp[61:60] : satp[61:60]; c.asid = v ? vsatp[59:44] : satp[59:44]; c.root = v ? vsatp[43:0] : satp[43:0];
    c.gmode = hgatp[61:60]; c.vmid = v ? hgatp[57:44] : '0; c.groot = hgatp[43:0];
    c.gpbmte = menvcfg[62]; c.gadue = menvcfg[61];
    c.pmm = p == 2'd3 ? mpmm : c.mxr ? 2'd0 : p == 2'd0 ? spmm : v ? henvcfg[33:32] : menvcfg[33:32];
    c.pbmte = v ? henvcfg[62] : menvcfg[62]; c.adue = v ? henvcfg[61] : menvcfg[61];
    return c;
  endfunction
  wire [1:0] dprv = mprv ? mpp : prv;
  assign ictx = mkctx(virt, prv);
  assign dctx = mkctx(mprv ? mpv && mpp != 2'd3 : virt, dprv);
  always_comb begin hctx = mkctx(1'b1, {1'b0, spvp}); if (prv == 2'd0 && !spvp && !hctx.mxr) hctx.pmm = hupmm; end
  assign satp_wr = acc && wen && !illegal && ra inside {12'h180, 12'h280, 12'h680};
  assign satp_mch = satp_wr && nv[63:60] != rv[63:60];
  assign rdata = rv;
  assign vcw = acc && wen && !illegal && addr inside {12'h008, 12'h009, 12'h00a, 12'h00f};
  assign vcd = nv;

  // interrupts: M-level first, then those delegated to HS, then those delegated to the guest
  wire [13:0] pend = mip & mie;
  wire [13:0] pm = pend & ~mideleg & {14{prv != 2'd3 || mie_}};
  wire [13:0] ps = pend &  mideleg & ~hideleg & {14{virt || prv == 2'd0 || (prv == 2'd1 && sie_)}};
  wire [13:0] pv = pend &  hidel & {14{virt && (prv == 2'd0 || v_sie)}};
  wire [13:0] pp = |pm ? pm : |ps ? ps : (pv & VINT) >> 1;
  assign irq = |pp;
  assign irq_cause = pp[11] ? 4'd11 : pp[3] ? 4'd3 : pp[7] ? 4'd7 : pp[9] ? 4'd9 : pp[1] ? 4'd1 : pp[5] ? 4'd5 : pp[10] ? 4'd10 : pp[2] ? 4'd2 : pp[6] ? 4'd6 : 4'd13;

  wire [4:0] cause = (!trap_int && trap_cause == 5'd8) ? (virt && prv[0] ? 5'd10 : 5'd8 + 5'(prv)) : trap_cause;
  wire       to_s  = trap_int ? !(|pm) : prv != 2'd3 && medeleg[cause];                          // to HS or VS
  wire       to_v  = to_s && (trap_int ? !(|ps) : virt && hedeleg[cause]);
  wire [63:0] tv   = to_v ? vstvec : to_s ? stvec : mtvec;
  assign trap_vec  = {tv[63:2], 2'b0} + ((tv[0] && trap_int) ? 64'({cause, 2'b0}) : 64'd0);
  assign ret_pc    = mret ? mepc : virt ? vsepc : sepc;
  assign mret_ill  = prv != 2'd3;
  assign sret_ill  = prv == 2'd0 || (prv == 2'd1 && (virt ? vtsr : tsr));
  assign sret_vir  = virt;
  assign wfi_ill   = prv == 2'd0 || (prv != 2'd3 && tw) || (virt && vtw);
  assign wfi_vir   = virt && !tw;
  assign cbi_ill   = (prv != 2'd3 && menvcfg[5:4] == 0) || cbi_vir || (prv == 2'd0 && senvcfg[5:4] == 0);
  assign cbc_ill   = (prv != 2'd3 && !menvcfg[6]) || cbc_vir || (prv == 2'd0 && !senvcfg[6]);
  assign cbz_ill   = (prv != 2'd3 && !menvcfg[7]) || cbz_vir || (prv == 2'd0 && !senvcfg[7]);
  assign cbi_vir   = virt && menvcfg[5:4] != 0 && (henvcfg[5:4] == 0 || (prv == 2'd0 && senvcfg[5:4] == 0));
  assign cbc_vir   = virt && menvcfg[6] && (!henvcfg[6] || (prv == 2'd0 && !senvcfg[6]));
  assign cbz_vir   = virt && menvcfg[7] && (!henvcfg[7] || (prv == 2'd0 && !senvcfg[7]));
  assign sfence_ill = prv == 2'd0 || (prv == 2'd1 && (virt ? vtvm : tvm));
  assign sfence_vir = virt;
  assign sinval_ill = prv == 2'd0;                                      // sfence.w.inval, sfence.inval.ir
  assign sinval_vir = virt;
  assign hfence_ill = virt || prv == 2'd0;                              // these three fault as virtual whenever virt is set
  assign gfence_ill = hfence_ill || (prv == 2'd1 && tvm);
  assign hlv_ill    = virt || (prv == 2'd0 && !hu);

  // performance counters: selector 0x101 + n counts event n; bits 62:58 of the event register switch off M, S, U, VS and VU
  logic [3:0] hinc [32];
  wire  [5:0] hoff = prv == 2'd3 ? 6'd62 : 6'd61 - {4'b0, virt, ~prv[0]};
  always_comb for (int i = 0; i < 32; i++) begin
    hinc[i] = '0;
    for (int e = 0; e < NHEV; e++) if (hpe[i][55:0] == 56'(257 + e)) hinc[i] = hev[e];
    if (mcountinhibit[i] || hpe[i][hoff]) hinc[i] = '0;
  end

  always_ff @(posedge clk)
    if (rst) begin
      prv <= 2'd3; {mie_, mpie, sie_, spie, spp, mprv, sum, mxr, tvm, tw, tsr} <= '0; mpp <= 0; fsm <= 0; vsm <= 0; fflags <= 0; frm <= 0;
      mtvec <= 0; stvec <= 0; mepc <= 0; sepc <= 0; mcause <= 0; scause <= 0; mtval <= 0; stval <= 0; mscratch <= 0; sscratch <= 0;
      medeleg <= 0; mideleg <= VINT; mie <= 0; mipsw <= 0; mcycle <= 0; minstret <= 0; menvcfg <= 0; stimecmp <= '1; iskip <= 0;
      mcounteren <= 0; scounteren <= 0; mcountinhibit <= 0;
      pmpcfg <= '0; satp <= 0; senvcfg <= 0;
      {virt, mpv, gva, v_sie, v_spie, v_spp, v_sum, v_mxr, v_fs, v_vs, vtsr, vtw, vtvm, hu, spvp, spv, hgva} <= '0;
      mpmm <= 0; dot_en <= 0; hupmm <= 0; spmm <= 0; mse <= 0; hse <= 0; msenv <= 0; hsenv <= 0;
      vstvec <= 0; vsepc <= 0; vscause <= 0; vstval <= 0; vsscratch <= 0; vstimecmp <= 0; vsatp <= 0; hgatp <= 0;
      hedeleg <= 0; htimedelta <= 0; henvraw <= 0; htval <= 0; htinst <= 0; mtval2 <= 0; mtinst <= 0; hideleg <= 0; hvip <= 0; hcounteren <= 0;
      for (int i = 0; i < 16; i++) pmpraw[i] <= 0;
      for (int i = 0; i < 32; i++) begin hpm[i] <= 0; hpe[i] <= 0; end
    end else begin
      if (!mcountinhibit[0]) mcycle <= mcycle + 1;
      if (!mcountinhibit[2]) minstret <= minstret + 64'(ninstr) - 64'(ninstr != 0 && iskip);
      for (int i = 3; i < 32; i++) begin
        logic [64:0] n;
        n = {1'b0, hpm[i]} + 65'(hinc[i]);
        hpm[i] <= n[63:0];
        // only the first overflow raises the interrupt; software clears the flag to arm it again
        if (n[64] && !hpe[i][63]) begin hpe[i][63] <= 1; mipsw[13] <= 1; end
      end
      // an instruction that writes minstret is not counted by it
      if (acc && wen && !illegal && addr == 12'hb02) iskip <= 1; else if (ninstr != 0) iskip <= 0;
      fflags <= fflags | fp_fl;
      if (fp_dirty) begin fsm <= 2'd3; if (virt) v_fs <= 2'd3; end
      if (v_dirty || vcw) begin vsm <= 2'd3; if (virt) v_vs <= 2'd3; end
      if (trap) begin
        if (to_v) begin
          vsepc <= {trap_pc[63:1], 1'b0}; vscause <= {trap_int, 58'b0, cause}; vstval <= trap_val;
          v_spie <= v_sie; v_sie <= 0; v_spp <= prv[0]; prv <= 2'd1;
        end else if (to_s) begin
          sepc <= {trap_pc[63:1], 1'b0}; scause <= {trap_int, 58'b0, cause}; stval <= trap_val; htval <= trap_val2; htinst <= trap_inst;
          spie <= sie_; sie_ <= 0; spp <= prv[0]; prv <= 2'd1;
          spv <= virt; if (virt) spvp <= prv[0]; hgva <= trap_gva; virt <= 0;
        end else begin
          mepc <= {trap_pc[63:1], 1'b0}; mcause <= {trap_int, 58'b0, cause}; mtval <= trap_val; mtval2 <= trap_val2; mtinst <= trap_inst;
          mpie <= mie_; mie_ <= 0; mpp <= prv; prv <= 2'd3;
          mpv <= virt; gva <= trap_gva; virt <= 0;
        end
      end else if (mret) begin
        prv <= mpp; mie_ <= mpie; mpie <= 1; mpp <= 0; if (mpp != 2'd3) begin mprv <= 0; virt <= mpv; end
        mpv <= 0;
      end else if (sret && virt) begin
        prv <= {1'b0, v_spp}; v_sie <= v_spie; v_spie <= 1; v_spp <= 0;
      end else if (sret) begin
        prv <= {1'b0, spp}; sie_ <= spie; spie <= 1; spp <= 0; mprv <= 0; virt <= spv; spv <= 0;
      end else if (acc && wen && !illegal) begin
        unique case (ra) inside
          12'h001: begin fflags <= nv[4:0]; fsm <= 2'd3; if (virt) v_fs <= 2'd3; end
          12'h002: begin frm <= nv[2:0]; fsm <= 2'd3; if (virt) v_fs <= 2'd3; end
          12'h003: begin {frm, fflags} <= nv[7:0]; fsm <= 2'd3; if (virt) v_fs <= 2'd3; end
          12'h100: begin fsm <= nv[14:13]; vsm <= nv[10:9]; {mxr, sum} <= nv[19:18]; spp <= nv[8]; spie <= nv[5]; sie_ <= nv[1]; end
          12'h104: mie <= (mie & ~(mideleg & SINT)) | (nv[13:0] & mideleg & SINT);
          12'h105: stvec <= {nv[63:2], 1'b0, nv[0]};
          12'h106: scounteren <= nv[31:0];
          12'h10a: begin senvcfg <= nv[7:0] & 8'hf1; if (nv[5:4] == 2'd2) senvcfg[5:4] <= senvcfg[5:4]; if (nv[33:32] != 2'd1) spmm <= nv[33:32]; end
          12'h140: sscratch <= nv;
          12'h141: sepc <= {nv[63:1], 1'b0};
          12'h142: scause <= nv;
          12'h143: stval <= nv;
          12'h144: begin if (mideleg[1]) mipsw[1] <= nv[1]; if (mideleg[13]) mipsw[13] <= nv[13]; end
          12'h14d: stimecmp <= nv;
          12'h300: begin
            fsm <= nv[14:13]; vsm <= nv[10:9]; {mpv, gva} <= nv[39:38];
            {tsr, tw, tvm, mxr, sum, mprv} <= nv[22:17]; if (nv[12:11] != 2'd2) mpp <= nv[12:11];
            spp <= nv[8]; mpie <= nv[7]; spie <= nv[5]; mie_ <= nv[3]; sie_ <= nv[1];
          end
          12'h302: medeleg <= nv & 64'hf0_b7fe;
          12'h303: mideleg <= (nv[13:0] & SINT) | VINT;
          12'h304: mie <= nv[13:0] & 14'h2eee;
          12'h305: mtvec <= {nv[63:2], 1'b0, nv[0]};
          12'h306: mcounteren <= nv[31:0];
          12'h30a: begin menvcfg <= nv & 64'he000_0003_0000_00f1; if (nv[5:4] == 2'd2) menvcfg[5:4] <= menvcfg[5:4]; if (nv[33:32] == 2'd1) menvcfg[33:32] <= menvcfg[33:32]; end
          [12'h30c:12'h30f]: begin mse[addr[1:0]] <= nv[63]; if (addr[1:0] == 0) msenv <= nv[62]; end
          12'h320: mcountinhibit <= nv[31:0] & ~32'h2;
          [12'h323:12'h33f]: hpe[addr[4:0]] <= nv & 64'hfcff_ffff_ffff_ffff;
          12'h340: mscratch <= nv;
          12'h341: mepc <= {nv[63:1], 1'b0};
          12'h342: mcause <= nv;
          12'h343: mtval <= nv;
          12'h344: mipsw <= nv[13:0] & (SINT | 14'h4);
          12'h180: if (nv[63:60] inside {4'd0, 4'd8, 4'd9, 4'd10}) satp <= nv;     // an unsupported mode changes nothing
          12'h34a: mtinst <= nv;
          12'h34b: mtval2 <= nv;
          12'h200: begin v_fs <= nv[14:13]; v_vs <= nv[10:9]; {v_mxr, v_sum} <= nv[19:18]; v_spp <= nv[8]; v_spie <= nv[5]; v_sie <= nv[1]; end
          12'h204: mie <= (mie & ~(hidel & VINT)) | (14'(nv[12:0] << 1) & hidel & VINT);
          12'h205: vstvec <= {nv[63:2], 1'b0, nv[0]};
          12'h240: vsscratch <= nv;
          12'h241: vsepc <= {nv[63:1], 1'b0};
          12'h242: vscause <= nv;
          12'h243: vstval <= nv;
          12'h244: if (hidel[2]) mipsw[2] <= nv[1];
          12'h24d: vstimecmp <= nv;
          12'h280: if (nv[63:60] inside {4'd0, 4'd8, 4'd9, 4'd10}) vsatp <= nv;
          12'h600: begin {vtsr, vtw, vtvm} <= nv[22:20]; {hu, spvp, spv, hgva} <= nv[9:6]; if (nv[49:48] != 2'd1) hupmm <= nv[49:48]; end
          12'h602: hedeleg <= nv & 64'hb1ff;
          12'h603: hideleg <= nv[13:0] & VINT;
          12'h604: mie <= (mie & ~VINT) | (nv[13:0] & VINT);
          12'h605: htimedelta <= nv;
          12'h606: hcounteren <= nv[31:0];
          12'h60a: begin henvraw <= nv & {menvcfg[63:61], 61'h3_0000_00f1}; if (nv[5:4] == 2'd2) henvraw[5:4] <= henvraw[5:4]; if (nv[33:32] == 2'd1) henvraw[33:32] <= henvraw[33:32]; end
          [12'h60c:12'h60f]: begin hse[addr[1:0]] <= nv[63] && mse[addr[1:0]]; if (addr[1:0] == 0) hsenv <= nv[62] && msenv; end
          12'h7c0: dot_en <= nv[0];
          12'h747: if (nv[33:32] != 2'd1) mpmm <= nv[33:32];
          12'h643: htval <= nv;
          12'h644: mipsw[2] <= nv[2];
          12'h645: begin hvip <= nv[13:0] & 14'h440; mipsw[2] <= nv[2]; end
          12'h64a: htinst <= nv;
          12'h680: hgatp <= {nv[63:60] inside {4'd0, 4'd8, 4'd9, 4'd10} ? nv[63:60] : hgatp[63:60], 2'b0, nv[57:44], nv[43:2], 2'b0};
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
