// l2.sv - 512 KiB, 8-way, non-blocking unified L2 with a stream prefetcher
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module l2 import ooo_pkg::*; #(parameter int LAT = 10, NM = 32) (
  input  logic          clk, rst, nopf,
  // L1D
  input  logic          d_v, d_we,
  input  logic [57:0]   d_line,
  input  logic [511:0]  d_wd,
  input  logic [4:0]    d_id,
  input  logic          d_fl, d_inv,          // write the line to memory if dirty; also drop it
  output logic          d_fdone,              // it has reached memory
  output logic          d_rdy,
  output logic          dr_v,
  output logic [4:0]    dr_id,
  output logic [511:0]  dr_d,
  input  logic          dr_rdy,
  // L1I
  input  logic          i_v,
  input  logic [57:0]   i_line,
  input  logic [1:0]    i_id,
  output logic          i_rdy,
  output logic          ir_v,
  output logic [1:0]    ir_id,
  output logic [511:0]  ir_d,
  // memory
  output logic          m_v, m_we,
  output logic [57:0]   m_line,
  output logic [511:0]  m_wd,
  output logic [4:0]    m_id,
  input  logic          m_rdy,
  input  logic          mr_v,
  input  logic [4:0]    mr_id,
  input  logic [511:0]  mr_d,
  output logic          mr_rdy,
  output logic          ev_miss, ev_pf
);
  localparam int W = 8, S = 10;
  typedef enum logic [1:0] {SD, SI, SP} src_t;
  logic [57-S:0]  tag [1 << S][W];
  logic [W-1:0]   val [1 << S], dir [1 << S], ref_ [1 << S];
  logic [511:0]   dat [W << S];

  typedef struct packed {logic v; src_t src; logic we, fl, inv; logic [57:0] line; logic [4:0] id; logic [511:0] d;} req_t;
  req_t s1;
  typedef struct packed {logic v, sent, want; src_t src; logic [4:0] id; logic [57:0] line;} ms_t;
  ms_t ms [NM];

  // stream prefetcher
  typedef struct packed {logic v, conf; logic [57:0] last, ptr;} st_t;
  st_t        str [8];
  logic [2:0] strr;
  logic       pv;
  logic [2:0] pi;
  always_comb begin
    pv = 0; pi = 0;
    for (int i = 0; i < 8; i++) if (!nopf && str[i].v && str[i].conf && str[i].ptr <= str[i].last + 58'd12) begin pv = 1; pi = 3'(i); end
  end

  // ---- lookup
  logic         hit, mhit, mfree, s1_go;
  logic [2:0]   way, vic;
  logic [4:0]   mi, fi;
  logic [5:0]   nfree;
  wire [S-1:0]  set = s1.line[S-1:0];
  // write-back queue to memory
  logic [57:0]  wl [8];
  logic [511:0] wd [8];
  logic [3:0]   ww, wr;
  wire          wfull = 4'(ww - wr) >= 4'd8;

  function automatic logic [2:0] victim(input logic [W-1:0] v, input logic [W-1:0] r);
    victim = '0;
    for (int w = W-1; w >= 0; w--) if (!r[w]) victim = 3'(w);
    for (int w = W-1; w >= 0; w--) if (!v[w]) victim = 3'(w);
  endfunction
  function automatic logic [W-1:0] touch(input logic [W-1:0] r, input logic [2:0] w);
    touch = r | (8'd1 << w);
    if (&touch) touch = 8'd1 << w;
  endfunction

  wire [57:0]  ml = ms[mr_id].line;
  wire [2:0]   mvic = victim(val[ml[S-1:0]], ref_[ml[S-1:0]]);
  wire         mvd = val[ml[S-1:0]][mvic] && dir[ml[S-1:0]][mvic];
  assign mr_rdy = !mvd || !wfull;
  wire         mfill = mr_v && mr_rdy;

  always_comb begin
    hit = 0; way = 0; mhit = 0; mi = 0; mfree = 0; fi = 0; nfree = 0;
    for (int w = 0; w < W; w++) if (val[set][w] && tag[set][w] == s1.line[57:S]) begin hit = 1; way = 3'(w); end
    for (int m = NM-1; m >= 0; m--) begin
      if (ms[m].v && ms[m].line == s1.line) begin mhit = 1; mi = 5'(m); end
      if (!ms[m].v) begin mfree = 1; fi = 5'(m); nfree = nfree + 1; end
    end
    vic = victim(val[set], ref_[set]);
    s1_go = 1;
    if (s1.v) begin
      if (mr_v) s1_go = 0;                                                   // a fill has the arrays
      else if (s1.fl) s1_go = !mhit && !wfull;
      else if (s1.we) s1_go = hit || (!mhit && !(val[set][vic] && dir[set][vic] && wfull));
      else if (s1.src == SP) s1_go = 1;                                      // prefetches never wait
      else if (!hit) s1_go = mhit ? !ms[mi].want : mfree;
    end
  end
  assign d_rdy = s1_go;
  assign i_rdy = s1_go && !d_v;

  // ---- responses: a fixed-latency pipe for hits, then one queue per L1
  typedef struct packed {logic v; src_t src; logic [4:0] id; logic [511:0] d;} rs_t;
  rs_t          pipe [LAT];
  logic [516:0] dq [32];
  logic [513:0] iq_ [32];
  logic [5:0]   dw, dr, iw, ir;
  assign dr_v = dw != dr;
  assign {dr_id, dr_d} = dq[dr[4:0]];
  assign ir_v = iw != ir;
  assign {ir_id, ir_d} = iq_[ir[4:0]];

  logic       flp;                                                           // waiting for the write queue to empty
  logic       sv;
  logic [4:0] si;
  always_comb begin
    sv = 0; si = 0;
    for (int m = NM-1; m >= 0; m--) if (ms[m].v && !ms[m].sent) begin sv = 1; si = 5'(m); end
    m_we = ww != wr; m_v = m_we || sv; m_line = m_we ? wl[wr[2:0]] : ms[si].line; m_wd = wd[wr[2:0]]; m_id = si;
  end

  always_ff @(posedge clk) begin
    ev_miss <= 0; ev_pf <= 0; d_fdone <= 0;
    if (rst) begin
      s1 <= '0; ww <= 0; wr <= 0; dw <= 0; dr <= 0; iw <= 0; ir <= 0; strr <= 0; flp <= 0;
      for (int i = 0; i < (1 << S); i++) begin val[i] <= 0; dir[i] <= 0; ref_[i] <= 0; end
      for (int i = 0; i < NM; i++) ms[i] <= '0;
      for (int i = 0; i < LAT; i++) pipe[i] <= '0;
      for (int i = 0; i < 8; i++) str[i] <= '0;
    end else begin
      logic [5:0] dwn, iwn; logic [3:0] wwn;
      dwn = dw; iwn = iw; wwn = ww;
      // accept
      if (s1_go) begin
        if (d_v) begin
          s1 <= '{1'b1, SD, d_we, d_fl, d_inv, d_line, d_id, d_wd};
          if (!d_we && !d_fl) begin
            // follow or start an ascending stream
            logic f;
            f = 0;
            for (int i = 0; i < 8; i++)
              if (!f && str[i].v && d_line > str[i].last && d_line <= str[i].last + 58'd2) begin
                f = 1; str[i].last <= d_line; str[i].conf <= 1;
                if (!str[i].conf || str[i].ptr <= d_line) str[i].ptr <= d_line + 1;
              end else if (!f && str[i].v && d_line == str[i].last) f = 1;
            if (!f) begin str[strr] <= '{1'b1, 1'b0, d_line, d_line + 58'd1}; strr <= strr + 1; end
          end
        end else if (i_v) s1 <= '{1'b1, SI, 1'b0, 1'b0, 1'b0, i_line, {2'b0, i_id}, 512'b0};
        else if (pv) begin
          s1 <= '{1'b1, SP, 1'b0, 1'b0, 1'b0, str[pi].ptr, 4'b0, 512'b0};
          str[pi].ptr <= str[pi].ptr + 1;
          if (str[pi].ptr[5:0] == 6'd63) str[pi].v <= 0;         // stop at the page boundary
        end else s1.v <= 0;
      end
      // look up
      pipe[0].v <= 0;
      for (int i = 1; i < LAT; i++) pipe[i] <= pipe[i-1];
      if (s1.v && s1_go) begin
        if (s1.fl) begin
          flp <= 1;
          if (hit && dir[set][way]) begin wl[wwn[2:0]] <= s1.line; wd[wwn[2:0]] <= dat[{set, way}]; wwn = wwn + 1; dir[set][way] <= 0; end
          if (hit && s1.inv) val[set][way] <= 0;
        end else if (s1.we) begin
          logic [2:0] w;
          w = hit ? way : vic;
          if (!hit && val[set][vic] && dir[set][vic]) begin
            wl[wwn[2:0]] <= {tag[set][vic], set}; wd[wwn[2:0]] <= dat[{set, vic}]; wwn = wwn + 1;
          end
          tag[set][w] <= s1.line[57:S]; val[set][w] <= 1; dir[set][w] <= 1; dat[{set, w}] <= s1.d;
          ref_[set] <= touch(ref_[set], w);
        end else if (hit) begin
          if (s1.src != SP) begin
            pipe[0] <= '{1'b1, s1.src, s1.id, dat[{set, way}]};
            ref_[set] <= touch(ref_[set], way);
          end
        end else if (mhit) begin
          if (s1.src != SP) begin ms[mi].want <= 1; ms[mi].src <= s1.src; ms[mi].id <= s1.id; end
        end else if (s1.src != SP || nfree > 6'd8) begin
          ms[fi] <= '{1'b1, 1'b0, s1.src != SP, s1.src, s1.id, s1.line};
          if (s1.src == SP) ev_pf <= 1; else ev_miss <= 1;
        end
      end
      // hits leaving the pipe
      if (pipe[LAT-1].v) begin
        if (pipe[LAT-1].src == SD) begin dq[dwn[4:0]] <= {pipe[LAT-1].id, pipe[LAT-1].d}; dwn = dwn + 1; end
        else begin iq_[iwn[4:0]] <= {pipe[LAT-1].id[1:0], pipe[LAT-1].d}; iwn = iwn + 1; end
      end
      // memory
      if (m_v && m_rdy) begin if (m_we) wr <= wr + 1; else ms[si].sent <= 1; end
      if (mfill) begin
        ms[mr_id].v <= 0;
        if (mvd) begin wl[wwn[2:0]] <= {tag[ml[S-1:0]][mvic], ml[S-1:0]}; wd[wwn[2:0]] <= dat[{ml[S-1:0], mvic}]; wwn = wwn + 1; end
        tag[ml[S-1:0]][mvic] <= ml[57:S]; val[ml[S-1:0]][mvic] <= 1; dir[ml[S-1:0]][mvic] <= 0; dat[{ml[S-1:0], mvic}] <= mr_d;
        ref_[ml[S-1:0]] <= touch(ref_[ml[S-1:0]], mvic);
        if (ms[mr_id].want) begin
          if (ms[mr_id].src == SD) begin dq[dwn[4:0]] <= {ms[mr_id].id, mr_d}; dwn = dwn + 1; end
          else begin iq_[iwn[4:0]] <= {ms[mr_id].id[1:0], mr_d}; iwn = iwn + 1; end
        end
      end
      if (flp && ww == wr) begin flp <= 0; d_fdone <= 1; end
      if (dr_v && dr_rdy) dr <= dr + 1;
      if (ir_v) ir <= ir + 1;
      dw <= dwn; iw <= iwn; ww <= wwn;
    end
  end
endmodule
