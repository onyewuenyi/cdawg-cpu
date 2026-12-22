// cdawg_top.sv - core + L2, with memory, device and trace ports for the test harness
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module cdawg_top import ooo_pkg::*; (
  input  logic clk, rst, nopf, vund,
  input  logic [63:0] reset_pc,
  input  logic mtip, msip, meip, seip,
  input  logic [63:0] mtime,
  output logic m_v, m_we,
  output logic [57:0] m_line,
  output logic [511:0] m_wd,
  output logic [4:0] m_id,
  input  logic m_rdy, mr_v,
  input  logic [4:0] mr_id,
  input  logic [511:0] mr_d,
  output logic mr_rdy,
  output logic io_v, io_we,
  output logic [63:0] io_addr, io_wd,
  output logic [1:0] io_size,
  input  logic io_ack,
  input  logic [63:0] io_rd,
  output logic [CW-1:0] tr_v, tr_rdv, tr_sync,
  output logic [CW-1:0][63:0] tr_pc, tr_wd,
  output logic [CW-1:0][31:0] tr_instr,
  output logic [CW-1:0][5:0] tr_rd,
  output logic tr_trap, tr_int,
  output logic [4:0] tr_cause,
  output logic [63:0] tr_tval,
  output logic st_v,
  output logic [63:0] st_addr, st_data,
  output logic [1:0] st_size,
  output logic [63:0] tr_satp, tr_vsatp, tr_hgatp,
  output logic [1:0] tr_prv, tr_dprv,
  output logic tr_virt, tr_dvirt,
  output logic [1:0] tr_dpmm,
  output logic [CW-1:0] tr_vs,
  output logic [CW-1:0][63:0] tr_vsl, tr_vsp,
  output logic [CW-1:0][127:0] tr_vsq,
  output logic [CW-1:0][15:0] tr_vsm,
  output logic tr_vst,
  output logic [63:0] tr_vsa, tr_vsd,
  output logic [1:0] tr_vss,
  output logic [2:0] td_n,
  output logic [3:0] td_why,
  output logic [17:0] ev
);
  logic d_fl, d_inv, d_fdone;
  logic i_v, i_rdy, ir_v, d_v, d_we, d_rdy, dr_v, dr_rdy;
  logic [57:0] i_line, d_line;
  logic [1:0] i_id, ir_id;
  logic [4:0] d_id, dr_id;
  logic [511:0] ir_d, d_wd, dr_d;
  core core(.*, .ev(ev[15:0]));
  l2 l2(.*, .ev_miss(ev[16]), .ev_pf(ev[17]));
endmodule
