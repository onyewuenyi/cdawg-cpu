// cdawg_top.sv - the cores and the L2 they share, with memory, device and trace ports for the test harness
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module cdawg_top import ooo_pkg::*; (
  input  logic clk, rst, nopf, vund,
  input  logic [NC-1:0] off,                  // keep this core in reset
  input  logic [63:0] reset_pc,
  input  logic [NC-1:0] mtip, msip, meip, seip,
  input  logic [63:0] mtime,
  output logic m_v, m_we,
  output logic [57:0] m_line,
  output logic [511:0] m_wd,
  output logic [5:0] m_id,
  input  logic m_rdy, mr_v,
  input  logic [5:0] mr_id,
  input  logic [511:0] mr_d,
  output logic mr_rdy,
  output logic io_v, io_we,
  output logic [HTL-1:0] io_hart,             // the core that makes this device access
  output logic [63:0] io_addr, io_wd,
  output logic [1:0] io_size,
  input  logic io_ack,
  input  logic [63:0] io_rd,
  output logic [NC-1:0][CW-1:0] tr_v, tr_rdv, tr_sync,
  output logic [NC-1:0][CW-1:0][63:0] tr_pc, tr_wd,
  output logic [NC-1:0][CW-1:0][31:0] tr_instr,
  output logic [NC-1:0][CW-1:0][5:0] tr_rd,
  output logic [NC-1:0] tr_trap, tr_int,
  output logic [NC-1:0][4:0] tr_cause,
  output logic [NC-1:0][63:0] tr_tval,
  output logic [NC-1:0] st_v,
  output logic [NC-1:0][63:0] st_addr, st_data,
  output logic [NC-1:0][1:0] st_size,
  output logic [NC-1:0][63:0] tr_satp, tr_vsatp, tr_hgatp,
  output logic [NC-1:0][1:0] tr_prv, tr_dprv,
  output logic [NC-1:0] tr_virt, tr_dvirt,
  output logic [NC-1:0][1:0] tr_dpmm,
  output logic [NC-1:0][CW-1:0] tr_vs,
  output logic [NC-1:0][CW-1:0][63:0] tr_vsl, tr_vsp,
  output logic [NC-1:0][CW-1:0][127:0] tr_vsq,
  output logic [NC-1:0][CW-1:0][15:0] tr_vsm,
  output logic [NC-1:0] tr_vst,
  output logic [NC-1:0][63:0] tr_vsa, tr_vsd,
  output logic [NC-1:0][1:0] tr_vss,
  // writes of the data caches (memw_t)
  output logic [NC-1:0] mw_v, mw_ns, mw_z, mw_x, mw_pv,
  output logic [NC-1:0][63:0] mw_a, mw_l2, mw_pa, mw_pd,
  output logic [NC-1:0][127:0] mw_d,
  output logic [NC-1:0][15:0] mw_bm,
  output logic [NC-1:0][3:0] td_n,
  output logic [NC-1:0][3:0] td_why,
  output logic [NC-1:0][3:0] td_el, td_c,
  output logic [16*NC+1:0] ev                 // 16 of each core, then the two of the L2
);
  logic [NC-1:0] i_v, i_rdy, ir_v, d_v, d_we, d_m, d_fl, d_inv, d_fdone, d_rdy, dr_v, dr_rdy;
  logic [NC-1:0][57:0] i_line, d_line;
  logic [NC-1:0][1:0]  d_sp;
  logic [NC-1:0][1:0] i_id, ir_id;
  logic [NC-1:0][5:0] d_id;
  logic [NC-1:0][511:0] ir_d, d_wd;
  wbk_t [NC-1:0] d_wk;
  l1r_t [NC-1:0] dr;
  // device accesses take turns; one that has started keeps the port until it is acknowledged
  logic [NC-1:0] c_iov, c_iowe, c_ioack;
  logic [NC-1:0][63:0] c_ioa, c_iod;
  logic [NC-1:0][1:0] c_ios;
  logic [HTL-1:0] last, sel;
  logic busy;
  always_comb begin
    sel = last;
    if (!busy) for (int k = NC; k > 0; k--) if (c_iov[HTL'((32'(last) + k) % NC)]) sel = HTL'((32'(last) + k) % NC);
    io_v = c_iov[sel]; io_we = c_iowe[sel]; io_addr = c_ioa[sel]; io_wd = c_iod[sel]; io_size = c_ios[sel]; io_hart = sel;
    c_ioack = '0; c_ioack[sel] = io_ack;
  end
  always_ff @(posedge clk) if (rst) begin last <= '0; busy <= 0; end else if (io_v) begin last <= sel; busy <= !io_ack; end
  // the ports of core c, which commits up to W instructions per cycle
`define CORE_PORTS(W) \
    .clk, .rst(rst || off[c]), .hartid(HTL'(c)), .reset_pc, .nopf, .vund, .mtip(mtip[c]), .msip(msip[c]), .meip(meip[c]), .seip(seip[c]), .mtime, \
    .i_v(i_v[c]), .i_line(i_line[c]), .i_id(i_id[c]), .i_rdy(i_rdy[c]), .ir_v(ir_v[c]), .ir_id(ir_id[c]), .ir_d(ir_d[c]), \
    .d_v(d_v[c]), .d_we(d_we[c]), .d_m(d_m[c]), .d_wk(d_wk[c]), .d_line(d_line[c]), .d_sp(d_sp[c]), .d_wd(d_wd[c]), .d_id(d_id[c]), .d_fl(d_fl[c]), .d_inv(d_inv[c]), \
    .d_fdone(d_fdone[c]), .d_rdy(d_rdy[c]), .dr_v(dr_v[c]), .dr(dr[c]), .dr_rdy(dr_rdy[c]), \
    .io_v(c_iov[c]), .io_we(c_iowe[c]), .io_addr(c_ioa[c]), .io_wd(c_iod[c]), .io_size(c_ios[c]), .io_ack(c_ioack[c]), .io_rd, \
    .tr_v(tr_v[c][(W)-1:0]), .tr_rdv(tr_rdv[c][(W)-1:0]), .tr_sync(tr_sync[c][(W)-1:0]), .tr_pc(tr_pc[c][(W)-1:0]), .tr_wd(tr_wd[c][(W)-1:0]), .tr_instr(tr_instr[c][(W)-1:0]), .tr_rd(tr_rd[c][(W)-1:0]), \
    .tr_trap(tr_trap[c]), .tr_int(tr_int[c]), .tr_cause(tr_cause[c]), .tr_tval(tr_tval[c]), \
    .st_v(st_v[c]), .st_addr(st_addr[c]), .st_data(st_data[c]), .st_size(st_size[c]), \
    .tr_satp(tr_satp[c]), .tr_vsatp(tr_vsatp[c]), .tr_hgatp(tr_hgatp[c]), .tr_prv(tr_prv[c]), .tr_dprv(tr_dprv[c]), .tr_virt(tr_virt[c]), .tr_dvirt(tr_dvirt[c]), .tr_dpmm(tr_dpmm[c]), \
    .tr_vs(tr_vs[c][(W)-1:0]), .tr_vsl(tr_vsl[c][(W)-1:0]), .tr_vsp(tr_vsp[c][(W)-1:0]), .tr_vsq(tr_vsq[c][(W)-1:0]), .tr_vsm(tr_vsm[c][(W)-1:0]), .tr_vst(tr_vst[c]), .tr_vsa(tr_vsa[c]), .tr_vsd(tr_vsd[c]), .tr_vss(tr_vss[c]), \
    .mw(mw[c]), .td_n(td_n[c]), .td_why(td_why[c]), .td_el(td_el[c]), .td_c(td_c[c]), .ev(ev[16*c +: 16])
  memw_t [NC-1:0] mw;
  for (genvar c = 0; c < NBIG; c++) begin : g
    core core(`CORE_PORTS(CW));
  end
`ifdef CDAWG_MIXED
  localparam int CWS = ooo_pkg_s::CW;
  for (genvar c = NBIG + NMID; c < NC; c++) begin : s
    core_s core(`CORE_PORTS(CWS));
    assign tr_v[c][CW-1:CWS] = '0; assign tr_rdv[c][CW-1:CWS] = '0; assign tr_sync[c][CW-1:CWS] = '0; assign tr_vs[c][CW-1:CWS] = '0;
    assign tr_pc[c][CW-1:CWS] = '0; assign tr_wd[c][CW-1:CWS] = '0; assign tr_instr[c][CW-1:CWS] = '0; assign tr_rd[c][CW-1:CWS] = '0;
    assign tr_vsl[c][CW-1:CWS] = '0; assign tr_vsp[c][CW-1:CWS] = '0; assign tr_vsq[c][CW-1:CWS] = '0; assign tr_vsm[c][CW-1:CWS] = '0;
  end
`endif
`ifdef CDAWG_THREE
  localparam int CWM = ooo_pkg_m::CW;
  for (genvar c = NBIG; c < NBIG + NMID; c++) begin : m
    core_m core(`CORE_PORTS(CWM));
    assign tr_v[c][CW-1:CWM] = '0; assign tr_rdv[c][CW-1:CWM] = '0; assign tr_sync[c][CW-1:CWM] = '0; assign tr_vs[c][CW-1:CWM] = '0;
    assign tr_pc[c][CW-1:CWM] = '0; assign tr_wd[c][CW-1:CWM] = '0; assign tr_instr[c][CW-1:CWM] = '0; assign tr_rd[c][CW-1:CWM] = '0;
    assign tr_vsl[c][CW-1:CWM] = '0; assign tr_vsp[c][CW-1:CWM] = '0; assign tr_vsq[c][CW-1:CWM] = '0; assign tr_vsm[c][CW-1:CWM] = '0;
  end
`endif
`undef CORE_PORTS
  for (genvar c = 0; c < NC; c++) begin : w
    assign {mw_v[c], mw_ns[c], mw_z[c], mw_x[c], mw_a[c]} = {mw[c].v, mw[c].ns, mw[c].z, mw[c].x, mw[c].a};
    assign mw_l2[c] = {mw[c].l2, 6'b0}; assign mw_d[c] = mw[c].d; assign mw_bm[c] = mw[c].bm; assign mw_pv[c] = mw[c].pv; assign mw_pa[c] = mw[c].pa; assign mw_pd[c] = mw[c].pd;
  end
  l2 l2(.*, .ev_miss(ev[16*NC]), .ev_pf(ev[16*NC+1]));
endmodule
