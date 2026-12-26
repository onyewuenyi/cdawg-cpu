// dispatch_buf.sv - renamed instructions that their scheduler has no room for wait here, in order and without wake-up logic
// Rename goes on while there is room here, so one full scheduler no longer stops the others from being filled.  The scheduler
// is offered the oldest instructions: those waiting here, then those of the group being renamed, which pass straight through
// when nothing waits.  Whether a source has its value is looked up when an instruction leaves, as rename does for the others.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module dispatch_buf import ooo_pkg::*; #(parameter int N = 16, NP = 4, NW = 9, NS = 3) (
  input  logic                    clk, rst,
  input  logic                    flush_all,
  input  redir_kill_t             kill,
  input  logic [DW-1:0]           in_v,                  // instructions of this kind in the group that rename is dispatching
  input  uop_t [DW-1:0]           in,
  input  logic [DW-1:0][NSRC-1:0] in_r,                  // operands already available, as rename sees them
  input  logic [DW-1:0][NP-1:0]   in_ports,
  input  logic [DWL-1:0]          need,                  // as many of this kind as the group has, or more
  output logic                    ready,                 // room for them
  input  logic [2*NPR-1:0]        prdy,                  // registers that have their value
  input  logic [NW-1:0]           wk_v,
  input  preg_t [NW-1:0]          wk_p,
  output logic [DW-1:0]           out_v,                 // the oldest candidates for the scheduler, in order
  output uop_t [DW-1:0]           out,
  output logic [DW-1:0][NSRC-1:0] out_r,
  output logic [DW-1:0][NP-1:0]   out_ports,
  input  logic [DW-1:0]           take                   // those that entered: the first few of them
);
  localparam int L = $clog2(N);                          // N is a power of two, 8 or more
  uop_t          q  [N];
  logic [NP-1:0] qp [N];
  logic [L-1:0]  head;
  logic [L:0]    cnt;
  assign ready = cnt <= (L+1)'(N) - (L+1)'(need);
  function automatic preg_t src(input uop_t u, input int k);
    case (k) 0: return u.ps1; 1: return u.ps2; 2: return u.ps3; 3: return u.ps4; default: return u.ps5; endcase
  endfunction

  // the group's instructions of this kind, packed together
  uop_t [DW-1:0]           pin;
  logic [DW-1:0][NSRC-1:0] pin_r;
  logic [DW-1:0][NP-1:0]   pin_p;
  logic [L:0]              nin;
  always_comb begin
    pin = '0; pin_r = '0; pin_p = '0; nin = '0;
    for (int i = 0; i < DW; i++) if (in_v[i]) begin pin[nin[2:0]] = in[i]; pin_r[nin[2:0]] = in_r[i]; pin_p[nin[2:0]] = in_ports[i]; nin = nin + 1; end
  end

  always_comb
    for (int e = 0; e < DW; e++) begin
      logic [L-1:0] x; logic [L:0] k2;
      x = head + L'(e); k2 = (L+1)'(e) - cnt;            // place here, or among the group's
      if ((L+1)'(e) < cnt) begin
        out[e] = q[x]; out_ports[e] = qp[x]; out_v[e] = 1; out_r[e] = '1;
        for (int k = 0; k < NS; k++) begin
          out_r[e][k] = prdy[src(q[x], k)];
          for (int w = 0; w < NW; w++) if (wk_v[w] && wk_p[w] == src(q[x], k)) out_r[e][k] = 1;
        end
      end else begin
        out[e] = pin[k2[2:0]]; out_ports[e] = pin_p[k2[2:0]]; out_r[e] = pin_r[k2[2:0]]; out_v[e] = k2 < nin;
      end
      if (flush_all || (kill.valid && younger(out[e].rob, kill.rob))) out_v[e] = 0;
    end

  always_ff @(posedge clk)
    if (rst || flush_all) begin head <= '0; cnt <= '0; end
    else begin
      logic [L:0] nt, keep;
      nt = '0;
      for (int e = 0; e < DW; e++) nt += (L+1)'(take[e]);
      // a misprediction removes the youngest, which are the last; nothing is renamed in that cycle
      keep = cnt;
      if (kill.valid) begin
        keep = '0;
        for (int j = 0; j < N; j++) if ((L+1)'(j) < cnt && !younger(q[L'(head + L'(j))].rob, kill.rob)) keep = keep + 1;
      end
      // the group goes behind those waiting; the first nt of all of them have left
      for (int e = 0; e < DW; e++) if ((L+1)'(e) < nin) begin q[L'(head + keep[L-1:0] + L'(e))] <= pin[e]; qp[L'(head + keep[L-1:0] + L'(e))] <= pin_p[e]; end
      head <= head + nt[L-1:0]; cnt <= keep + nin - nt;
    end
  need_room: assert property (@(posedge clk) disable iff (rst) nin <= (L+1)'(need));       // as decode counted
endmodule
