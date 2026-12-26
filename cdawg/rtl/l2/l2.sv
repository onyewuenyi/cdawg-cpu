// l2.sv - L2 cache shared by the cores, non-blocking, with the directory that keeps their L1 data caches coherent and stream prefetchers
// One core: 512 KiB.  Four: 4 MiB.  8 ways.  Every line in an L1 data cache is also here (inclusive); instruction caches are not tracked.
// Each line records which cores may hold it (shr) and whether that one core may write it (own).  Both err on the safe side: an L1 drops
// clean lines without a word, and stays recorded after writing a line back, so that it is still told when the line changes.  Its loads
// that ran early depend on that.
// A request that needs lines back from other cores, or a line from memory, becomes a transaction (ms).  Others for the same line are
// parked until it ends, so the lookup stage never waits for one, and answers to probes have a path of their own: no deadlock.
// Probes and lines travel to a core through one queue, so a probe cannot overtake the line it asks for.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module l2 import ooo_pkg::*; #(parameter int LAT = L2LAT, NM = NC == 1 ? 1 << MSL2 : 64, NP = 16) (
  input  logic                  clk, rst, nopf,
  // L1D to L2: a request (d_we = 0), or a line written back and the answer to a probe (d_we = 1), in order
  input  logic [NC-1:0]         d_v, d_we,
  input  logic [NC-1:0]         d_m,            // request: to write the line
  input  logic [NC-1:0]         d_fl, d_inv,    // request: write the line to memory if dirty; also drop it everywhere
  input  wbk_t [NC-1:0]         d_wk,
  input  logic [NC-1:0][57:0]   d_line,
  input  logic [NC-1:0][1:0]    d_sp,           // request: how large a region is mapped as one (see same_span)
  input  logic [NC-1:0][511:0]  d_wd,
  input  logic [NC-1:0][5:0]    d_id,           // miss register, or the number of the probe answered
  output logic [NC-1:0]         d_fdone,        // the line has reached memory
  output logic [NC-1:0]         d_rdy,
  // L2 to L1D: a line, or a probe with the line address in the data
  output logic [NC-1:0]         dr_v,
  output l1r_t [NC-1:0]         dr,
  input  logic [NC-1:0]         dr_rdy,
  // L1I
  input  logic [NC-1:0]         i_v,
  input  logic [NC-1:0][57:0]   i_line,
  input  logic [NC-1:0][1:0]    i_id,
  output logic [NC-1:0]         i_rdy,
  output logic [NC-1:0]         ir_v,
  output logic [NC-1:0][1:0]    ir_id,
  output logic [NC-1:0][511:0]  ir_d,
  // memory
  output logic                  m_v, m_we,
  output logic [57:0]           m_line,
  output logic [511:0]          m_wd,
  output logic [5:0]            m_id,
  input  logic                  m_rdy,
  input  logic                  mr_v,
  input  logic [5:0]            mr_id,
  input  logic [511:0]          mr_d,
  output logic                  mr_rdy,
  output logic                  ev_miss, ev_pf
);
  localparam int W = 8, S = L2S, ML = $clog2(NM), PL = $clog2(NP), NDQ = 128, NIQ = 16, WLL = 4;
  typedef enum logic [1:0] {SD, SI, SP} src_t;
  typedef logic [NC-1:0] cv_t;
  typedef logic [HTL-1:0] hid_t;
  function automatic cv_t one(input hid_t c); return cv_t'(1) << c; endfunction

  logic [57-S:0]  tag [1 << S][W];
  logic [W-1:0]   val [1 << S], dir [1 << S], ref_ [1 << S], own [1 << S];
  logic [W-1:0]   lck [1 << S];                 // the way belongs to a transaction
  cv_t            shr [1 << S][W];
  logic [511:0]   dat [W << S];

  typedef struct packed {
    logic v; src_t src; hid_t c; logic m, fl, inv; logic [57:0] line; logic [5:0] id;
    logic rr; logic [ML-1:0] t;                 // a transaction whose probes are answered, run again
    logic wk; logic [PL-1:0] pi;                // comes from parking place pi
  } req_t;
  typedef struct packed {
    logic v, prb, iss;                          // prb: waits for probes, not for memory; iss: runs again already
    logic sent, want;                           // memory: asked; someone waits for the line
    req_t q;
    logic [2:0] way;
    logic vw; logic [57:0] vline;               // the line to be replaced is being taken back from the L1s
    logic pinv; cv_t ack;                       // answers outstanding
  } ms_t;
  req_t s1;
  ms_t  ms [NM];
  typedef struct packed {logic v; hid_t c; wbk_t k; logic [57:0] line; logic [5:0] id; logic [511:0] d;} wb_t;
  wb_t  w1;
  // parked requests: for the end of transaction w, or for any resource.  The oldest that can run goes first, and one that has to wait
  // again keeps its place and its age: several cores that fight for a line all get it in turn
  typedef struct packed {logic v, act, res; logic [ML-1:0] w; req_t q;} pk_t;       // act: it is being looked up
  pk_t           pk [NP];
  logic [NP-1:0] pko [NP];                      // pko[a][b]: b was there before a

  // stream prefetchers, a set for each core.  A stream is a core that asks for one line after another, more or less: its loads and its
  // own prefetches come in any order.  The surer it is (c), the further ahead its lines are fetched; never past the end of the region
  // that is mapped as one.
  localparam int PD = 24 << (MSL2 - 5);            // most lines ahead: 12 at first, and 6 more for each line that follows
  typedef struct packed {logic v; logic [2:0] c; logic [1:0] sp; logic [57:0] last, ptr;} st_t;
  function automatic logic ahead(input st_t s);   // it has a line to ask for
    logic [5:0] r;
    r = 6'(s.c) * 6'd6 + 6'd6; if (r > 6'(PD)) r = 6'(PD);
    return s.v && s.c != 0 && s.ptr <= s.last + 58'(r) && same_span(s.ptr, s.last, s.sp);
  endfunction
  st_t        str [NC][8];
  logic [2:0] strr [NC];
  logic       pv;
  logic [2:0] pi;
  hid_t       pc, rrc, rrd;                     // rrc: the core with first choice this cycle; rrd: the same for new requests, by turns
  function automatic hid_t rot(input int k); rot = hid_t'((32'(rrc) + 32'(k)) % NC); endfunction
  always_comb begin
    pv = 0; pi = 0; pc = 0;
    for (int k = NC-1; k >= 0; k--)
      for (int i = 7; i >= 0; i--) if (!nopf && ahead(str[rot(k)][i])) begin pv = 1; pi = 3'(i); pc = rot(k); end
  end

  // write-back queue to memory
  logic [57:0]    wl [1 << WLL];
  logic [511:0]   wd [1 << WLL];
  logic [WLL:0]   ww, wr;
  wire            wfull = (WLL+1)'(ww - wr) >= (WLL+1)'((1 << WLL) - 3);

  function automatic logic [2:0] victim(input logic [W-1:0] v, input logic [W-1:0] r, input logic [W-1:0] l);
    victim = '0;
    for (int w = W-1; w >= 0; w--) if (!l[w]) victim = 3'(w);
    for (int w = W-1; w >= 0; w--) if (!l[w] && !r[w]) victim = 3'(w);
    for (int w = W-1; w >= 0; w--) if (!l[w] && !v[w]) victim = 3'(w);
  endfunction
  function automatic logic [W-1:0] touch(input logic [W-1:0] r, input logic [2:0] w);
    touch = r | (8'd1 << w);
    if (&touch) touch = 8'd1 << w;
  endfunction

  // ---- lookup
  logic           hit, mhit, mfree, s1_go;
  logic [2:0]     way, vic;
  logic [ML-1:0]  mi, fi;
  logic [ML:0]    nfree;
  wire [S-1:0]    set = s1.line[S-1:0];
  cv_t            hs, need;                     // recorded cores; those to be asked first
  wire            mfill = mr_v && mr_rdy;
  assign mr_rdy = !ms[mr_id[ML-1:0]].vw;
  always_comb begin
    hit = 0; way = 0; mhit = 0; mi = 0; mfree = 0; fi = 0; nfree = 0;
    for (int w = 0; w < W; w++) if (val[set][w] && tag[set][w] == s1.line[57:S]) begin hit = 1; way = 3'(w); end
    for (int m = NM-1; m >= 0; m--) begin
      if (ms[m].v && !(s1.rr && s1.t == ML'(m)) && (ms[m].q.line == s1.line || (ms[m].vw && ms[m].vline == s1.line))) begin mhit = 1; mi = ML'(m); end
      if (!ms[m].v) begin mfree = 1; fi = ML'(m); nfree = nfree + 1; end
    end
    vic = victim(val[set], ref_[set], lck[set]);
    hs = shr[set][way];
    if (s1.fl)              need = s1.inv ? hs : own[set][way] ? hs & ~one(s1.c) : '0;
    else if (s1.src == SI)  need = own[set][way] ? hs : '0;      // the newest instructions may be in a data cache, its own included
    else if (s1.src == SP)  need = '0;
    else                    need = s1.m || own[set][way] ? hs & ~one(s1.c) : '0;
    s1_go = !mfill && !(w1.v && w1.line[S-1:0] == set);           // a fill or an answer has the arrays
  end

  // ---- what goes next: transactions to finish, parked requests, new ones, prefetches
  logic          rv, kv, dv, iv;
  logic [ML-1:0] ri;
  logic [PL-1:0] ki;
  hid_t          dc, ic, wc;
  logic          wv, ev;
  logic [ML-1:0] ei;                                              // a replaced line that is back from the L1s
  logic [PL:0]   pfree;
  logic [NP-1:0] pkok;
  always_comb begin
    rv = 0; ri = 0; ev = 0; ei = 0;
    for (int m = NM-1; m >= 0; m--) begin
      if (ms[m].v && ms[m].prb && !ms[m].iss && ms[m].ack == '0) begin rv = 1; ri = ML'(m); end
      if (ms[m].v && ms[m].vw && ms[m].ack == '0 && !wfull) begin ev = 1; ei = ML'(m); end
    end
    kv = 0; ki = 0; pfree = 0;
    for (int k = 0; k < NP; k++) begin
      pkok[k] = pk[k].v && !pk[k].act && (pk[k].res ? mfree && !wfull : !ms[pk[k].w].v);
      if (!pk[k].v) pfree = pfree + 1;
    end
    for (int k = 0; k < NP; k++) if (pkok[k] && (pko[k] & pkok) == '0) begin kv = 1; ki = PL'(k); end
    dv = 0; dc = 0; iv = 0; ic = 0; wv = 0; wc = 0;
    for (int k = NC-1; k >= 0; k--) begin
      hid_t n; n = hid_t'((32'(rrd) + 32'(k)) % NC);
      if (d_v[n] && !d_we[n]) begin dv = 1; dc = n; end
      if (i_v[rot(k)]) begin iv = 1; ic = rot(k); end
      if (d_v[rot(k)] && d_we[rot(k)]) begin wv = 1; wc = rot(k); end
    end
    d_rdy = '0; i_rdy = '0;
    if (wv) d_rdy[wc] = 1;
    if (s1_go && !rv && !kv && pfree > 2) begin if (dv) d_rdy[dc] = 1; else if (iv) i_rdy[ic] = 1; end
  end

  // ---- answers: a fixed-latency pipe, then two queues per core
  typedef struct packed {logic v; src_t src; cv_t to; l1r_t r;} rs_t;
  rs_t                       pipe [LAT];
  l1r_t                      dq [NC][NDQ];
  logic [513:0]              iq_ [NC][NIQ];
  logic [$clog2(NDQ):0]      dw [NC], drp [NC];
  logic [$clog2(NIQ):0]      iw [NC], ir [NC];
  always_comb for (int c = 0; c < NC; c++) begin
    dr_v[c] = dw[c] != drp[c]; dr[c] = dq[c][drp[c][$clog2(NDQ)-1:0]];
    ir_v[c] = iw[c] != ir[c]; {ir_id[c], ir_d[c]} = iq_[c][ir[c][$clog2(NIQ)-1:0]];
  end

  cv_t            flp;                          // a flushed line is on its way to memory: until the queue has passed fp
  logic [WLL:0]   fp [NC];
  logic           sv;
  logic [ML-1:0]  si;
  always_comb begin
    sv = 0; si = 0;
    for (int m = NM-1; m >= 0; m--) if (ms[m].v && !ms[m].prb && !ms[m].sent) begin sv = 1; si = ML'(m); end
    m_we = ww != wr; m_v = m_we || sv; m_line = m_we ? wl[wr[WLL-1:0]] : ms[si].q.line; m_wd = wd[wr[WLL-1:0]]; m_id = 6'(si);
  end

  always_ff @(posedge clk) begin
    ev_miss <= 0; ev_pf <= 0; d_fdone <= '0;
    rrc <= rst || 32'(rrc) == NC - 1 ? '0 : rrc + 1'b1;
    if (rst) begin
      s1 <= '0; w1 <= '0; ww <= 0; wr <= 0; flp <= '0; rrd <= '0;
      for (int i = 0; i < (1 << S); i++) begin val[i] <= 0; dir[i] <= 0; ref_[i] <= 0; own[i] <= 0; lck[i] <= 0; end
      for (int i = 0; i < NM; i++) ms[i] <= '0;
      for (int i = 0; i < NP; i++) begin pk[i] <= '0; pko[i] <= '0; end
      for (int i = 0; i < LAT; i++) pipe[i] <= '0;
      for (int c = 0; c < NC; c++) begin dw[c] <= 0; drp[c] <= 0; iw[c] <= 0; ir[c] <= 0; strr[c] <= 0; for (int i = 0; i < 8; i++) str[c][i] <= '0; end
    end else begin
      logic [WLL:0] wwn; logic park, pres;
      wwn = ww; park = 0; pres = 0;
      // ---- accept
      w1.v <= wv;
      if (wv) w1 <= '{1'b1, wc, d_wk[wc], d_line[wc], d_id[wc], d_wd[wc]};
      if (s1_go) begin
        s1.v <= 0;
        if (rv) begin s1 <= ms[ri].q; s1.v <= 1; s1.rr <= 1; s1.t <= ri; s1.wk <= 0; ms[ri].iss <= 1; end
        else if (kv) begin s1 <= pk[ki].q; s1.wk <= 1; s1.pi <= ki; pk[ki].act <= 1; end
        else if (dv && pfree > 2) begin
          rrd <= 32'(dc) == NC - 1 ? '0 : dc + 1'b1;
          s1 <= '{1'b1, SD, dc, d_m[dc], d_fl[dc], d_inv[dc], d_line[dc], d_id[dc], 1'b0, ML'(0), 1'b0, PL'(0)};
          if (!d_fl[dc]) begin
            // follow or start an ascending stream
            logic f;
            f = 0;
            for (int i = 0; i < 8; i++) begin
              logic signed [57:0] g;
              g = $signed(d_line[dc] - str[dc][i].last);
              if (!f && str[dc][i].v && g >= -16 && g <= 4) begin
                f = 1;
                if (g > 0) begin
                  str[dc][i].last <= d_line[dc]; str[dc][i].sp <= d_sp[dc]; if (!(&str[dc][i].c)) str[dc][i].c <= str[dc][i].c + 1;
                  if (str[dc][i].c == 0 || str[dc][i].ptr <= d_line[dc]) str[dc][i].ptr <= d_line[dc] + 1;
                end
              end
            end
            if (!f) begin str[dc][strr[dc]] <= '{1'b1, 3'd0, d_sp[dc], d_line[dc], d_line[dc] + 58'd1}; strr[dc] <= strr[dc] + 1; end
          end
        end else if (iv && pfree > 2) s1 <= '{1'b1, SI, ic, 1'b0, 1'b0, 1'b0, i_line[ic], {4'b0, i_id[ic]}, 1'b0, ML'(0), 1'b0, PL'(0)};
        else if (pv && !dv && !iv && nfree > (ML+1)'(9)) begin                // it would be lost if it found no free register
          s1 <= '{1'b1, SP, pc, 1'b0, 1'b0, 1'b0, str[pc][pi].ptr, 6'b0, 1'b0, ML'(0), 1'b0, PL'(0)};
          str[pc][pi].ptr <= str[pc][pi].ptr + 1;
        end
      end

      // ---- a line written back, or an answer to a probe.  The line is always here: L1 lines are included in L2
      if (w1.v) begin
        logic [S-1:0] x; logic [2:0] w; logic f;
        x = w1.line[S-1:0]; w = '0; f = 0;
        for (int k = 0; k < W; k++) if (val[x][k] && tag[x][k] == w1.line[57:S]) begin w = 3'(k); f = 1; end
        if (f) begin
          if (w1.k.dat) begin dat[{x, w}] <= w1.d; dir[x][w] <= 1; end
          if (w1.k.ack || !w1.k.keep) own[x][w] <= 0;
          if (w1.k.ack && ms[w1.id[ML-1:0]].pinv) shr[x][w] <= shr[x][w] & ~one(w1.c);
        end
`ifdef CDAWG_CHECK
        assert (f) else $error("L2: an L1 answered for line %h, which is not here", w1.line);
        assert (!w1.k.ack || ms[w1.id[ML-1:0]].ack[w1.c]) else $error("L2: unexpected answer from core %0d", w1.c);
`endif
        if (w1.k.ack) ms[w1.id[ML-1:0]].ack[w1.c] <= 0;
      end

      // ---- look up
      pipe[0].v <= 0;
      for (int i = 1; i < LAT; i++) pipe[i] <= pipe[i-1];
      if (s1.v && s1_go) begin
        logic start;                                                       // ask other cores first
        start = 0;
        if (mhit) begin
          if (s1.src != SP) begin
            if (!s1.fl && !ms[mi].prb && !ms[mi].want && ms[mi].q.line == s1.line) begin ms[mi].want <= 1; ms[mi].q <= s1; end    // was only prefetched
            else park = 1;
          end
        end else if (hit && need != '0) begin
          if (mfree) start = 1; else begin park = 1; pres = 1; end
        end else if (s1.fl) begin
          if (wfull) begin if (s1.rr) ms[s1.t].iss <= 0; else begin park = 1; pres = 1; end end
          else begin
            if (hit && dir[set][way]) begin wl[wwn[WLL-1:0]] <= s1.line; wd[wwn[WLL-1:0]] <= dat[{set, way}]; wwn = wwn + 1; dir[set][way] <= 0; end
            if (hit && s1.inv) begin val[set][way] <= 0; own[set][way] <= 0; end
            flp[s1.c] <= 1; fp[s1.c] <= wwn;
            if (s1.rr) begin ms[s1.t].v <= 0; lck[set][way] <= 0; end
          end
        end else if (hit) begin
          if (s1.src != SP) begin
            logic w;
            w = s1.src == SD && (s1.m || (hs & ~one(s1.c)) == '0);          // alone: it may write, too
            pipe[0] <= '{1'b1, s1.src, one(s1.c), '{1'b0, 1'b0, w, s1.id, dat[{set, way}]}};
            ref_[set] <= touch(ref_[set], way);
            if (s1.src == SD) begin shr[set][way] <= hs | one(s1.c); own[set][way] <= w; end
          end
          if (s1.rr) begin ms[s1.t].v <= 0; lck[set][way] <= 0; end
        end else begin
          cv_t vs; logic vd;
          vs = val[set][vic] ? shr[set][vic] : '0; vd = val[set][vic] && dir[set][vic];
          if (!mfree || lck[set][vic] || (vs == '0 && vd && wfull) || (s1.src == SP && nfree <= (ML+1)'(8))) begin
            if (s1.src != SP) begin park = 1; pres = 1; end
          end else begin
            ms[fi] <= '{1'b1, 1'b0, 1'b0, 1'b0, s1.src != SP, s1, vic, vs != '0, {tag[set][vic], set}, 1'b1, vs};
            lck[set][vic] <= 1;
            if (vs != '0) pipe[0] <= '{1'b1, SD, vs, '{1'b1, 1'b1, 1'b0, 6'(fi), 512'({tag[set][vic], set})}};       // take the old line back
            else begin
              val[set][vic] <= 0;
              if (vd) begin wl[wwn[WLL-1:0]] <= {tag[set][vic], set}; wd[wwn[WLL-1:0]] <= dat[{set, vic}]; wwn = wwn + 1; end
            end
            if (s1.src == SP) ev_pf <= 1; else ev_miss <= 1;
          end
        end
        if (start) begin
          logic inv;
          inv = s1.m || (s1.fl && s1.inv);
          ms[fi] <= '{1'b1, 1'b1, 1'b0, 1'b0, 1'b1, s1, way, 1'b0, 58'b0, inv, need};
          lck[set][way] <= 1;
          pipe[0] <= '{1'b1, SD, need, '{1'b1, inv, 1'b0, 6'(fi), 512'(s1.line)}};
        end
        if (s1.wk) begin                                                   // it goes, or waits on where it was
          pk[s1.pi].act <= 0; pk[s1.pi].v <= park; pk[s1.pi].res <= pres; pk[s1.pi].w <= mi;
          if (!park) for (int k = 0; k < NP; k++) pko[k][s1.pi] <= 0;
        end else if (park) begin
          logic g;
          g = 0;
          for (int k = 0; k < NP; k++) if (!g && !pk[k].v) begin
            g = 1; pk[k] <= '{1'b1, 1'b0, pres, mi, s1};
            for (int j = 0; j < NP; j++) pko[k][j] <= pk[j].v;
          end
        end
      end

      // ---- the L1s have given up a line that is being replaced
      if (ev) begin
        logic [S-1:0] x;
        x = ms[ei].vline[S-1:0];
        if (dir[x][ms[ei].way]) begin wl[wwn[WLL-1:0]] <= ms[ei].vline; wd[wwn[WLL-1:0]] <= dat[{x, ms[ei].way}]; wwn = wwn + 1; end
        val[x][ms[ei].way] <= 0; ms[ei].vw <= 0;
      end

      // ---- memory
      if (m_v && m_rdy) begin if (m_we) wr <= wr + 1; else ms[si].sent <= 1; end
      if (mfill) begin
        ms_t t; logic [S-1:0] x;
        t = ms[mr_id[ML-1:0]]; x = t.q.line[S-1:0];
        ms[mr_id[ML-1:0]].v <= 0;
        tag[x][t.way] <= t.q.line[57:S]; val[x][t.way] <= 1; dir[x][t.way] <= 0; lck[x][t.way] <= 0; dat[{x, t.way}] <= mr_d;
        ref_[x] <= touch(ref_[x], t.way);
        shr[x][t.way] <= t.want && t.q.src == SD ? one(t.q.c) : '0; own[x][t.way] <= t.want && t.q.src == SD;
      end

      // ---- to the queues of the L1s
      for (int c = 0; c < NC; c++) begin
        logic [$clog2(NDQ):0] dwn; logic [$clog2(NIQ):0] iwn;
        dwn = dw[c]; iwn = iw[c];
        if (pipe[LAT-1].v && pipe[LAT-1].to[c]) begin
          if (pipe[LAT-1].src == SD) begin dq[c][dwn[$clog2(NDQ)-1:0]] <= pipe[LAT-1].r; dwn = dwn + 1; end
          else begin iq_[c][iwn[$clog2(NIQ)-1:0]] <= {pipe[LAT-1].r.id[1:0], pipe[LAT-1].r.d}; iwn = iwn + 1; end
        end
        if (mfill && ms[mr_id[ML-1:0]].want && 32'(ms[mr_id[ML-1:0]].q.c) == c) begin
          if (ms[mr_id[ML-1:0]].q.src == SD) begin dq[c][dwn[$clog2(NDQ)-1:0]] <= '{1'b0, 1'b0, 1'b1, ms[mr_id[ML-1:0]].q.id, mr_d}; dwn = dwn + 1; end
          else begin iq_[c][iwn[$clog2(NIQ)-1:0]] <= {ms[mr_id[ML-1:0]].q.id[1:0], mr_d}; iwn = iwn + 1; end
        end
        dw[c] <= dwn; iw[c] <= iwn;
        if (dr_v[c] && dr_rdy[c]) drp[c] <= drp[c] + 1;
        if (ir_v[c]) ir[c] <= ir[c] + 1;
        if (flp[c] && fp[c] == wr) begin flp[c] <= 0; d_fdone[c] <= 1; end
      end
      ww <= wwn;
    end
  end
endmodule
