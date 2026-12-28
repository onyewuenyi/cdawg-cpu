// ooo_pkg.sv - shared types and sizing for the CDAWG out-of-order core
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
package ooo_pkg;
  // ---- cores that share the L2 ----
`ifdef CDAWG_QUAD
  localparam int NC     = 4;
  localparam int L2S    = 13;          // log2 sets of the L2: 8 ways of 64 bytes, 4 MiB
  localparam int L2LAT  = 16;          // cycles of an L2 hit inside the L2, a guess for its size
`else
  localparam int NC     = 1;
  localparam int L2S    = 10;          // 512 KiB
  localparam int L2LAT  = 10;
`endif
`ifdef CDAWG_THREE
  localparam int NBIG   = 1;           // the first cores are of this size, the next NMID mid-size copies, the others small copies
  localparam int NMID   = 1;           // (make_small_copy.py)
`elsif CDAWG_MIXED
  localparam int NBIG   = 2;
  localparam int NMID   = 0;
`else
  localparam int NBIG   = NC;          // all cores have the same size
  localparam int NMID   = 0;
`endif
  localparam int HTL    = NC > 1 ? $clog2(NC) : 1;
  // ---- machine width and window ----
  localparam int FH     = 16;          // halfwords in a fetch block (32 bytes)
  localparam int NSTD   = 2;           // store-data pipes
  localparam int NAR    = 97;          // architectural registers: x0-x31, f0-f31, v0-v31, vl
  localparam int AVL    = 96;
  localparam int NVX    = 2;           // vector pipes: all do simple integer work, the first NVFP floating point, the last NVMU multiply, the last permutes, reduces
  localparam int NSRC   = 5;           // most sources of one operation
  localparam int NFP    = 2;           // floating-point pipes
  localparam int NHEV   = 10;          // events the performance counters can count
  localparam int IBL    = 6;           // log2 instruction buffer entries
  // Three sizes of the same core.  They differ in width, in everything that holds instructions, and in the number of ALUs, load pipes
  // and vector units.
`ifdef CDAWG_MID
  localparam int DW     = 6;
  localparam int CW     = 6;
  localparam int NALU   = 4;
  localparam int NLD    = 2;
  localparam int RGL    = 6;
  localparam int RLL    = 8;
  localparam int PRL    = 8;
  localparam int LQL    = 6;
  localparam int SQL    = 6;
  localparam int FTQL   = 6;
  localparam int CKL    = 5;
  localparam int QINT   = 16;
  localparam int QMUL   = 16;
  localparam int QMEM   = 20;
  localparam int QSTD   = 20;
  localparam int QFP    = 24;
  localparam int QV     = 20;
  localparam int DBI    = 16;
  localparam int DBM    = 16;
  localparam int DBS    = 16;
  localparam int DBF    = 8;
  localparam int DBV    = 16;
  localparam int VPL    = 7;
  localparam int TAGEI  = 9;
  localparam int NDTLB  = 32;
  localparam int NVFP   = 1;
  localparam int NVMU   = 1;
  localparam int NXL    = 10;
  localparam int NDW    = 2;
  localparam int MSL    = 5;
  localparam int MSL2   = 5;
`else
`ifdef CDAWG_SMALL
  localparam int DW     = 4;           // decode / rename / dispatch width
  localparam int CW     = 4;           // commit width
  localparam int NALU   = 4;           // integer execution pipes, an even number: 0 and 1 also resolve branches
  localparam int NLD    = 2;           // load pipes
  localparam int RGL    = 5;           // log2 groups of the reorder buffer
  localparam int RLL    = 7;           // log2 entries of its log of registers written
  localparam int PRL    = 8;           // log2 physical registers, integer and floating point together
  localparam int LQL    = 5;           // log2 load queue entries
  localparam int SQL    = 4;           // log2 store queue entries
  localparam int FTQL   = 5;           // log2 fetch target queue entries
  localparam int CKL    = 4;           // log2 branch checkpoints
  localparam int QINT   = 8;           // scheduler entries for each ALU; a pair of them shares a queue
  localparam int QMUL   = 8;           // for the multiplier and the divider
  localparam int QMEM   = 12;          // for each load pipe, and for the addresses of stores
  localparam int QSTD   = 12;          // store-data scheduler
  localparam int QFP    = 12;          // floating-point scheduler
  localparam int QV     = 12;          // vector scheduler
  localparam int DBI    = 8;           // dispatch buffers, where instructions wait for room in a scheduler: integer,
  localparam int DBM    = 8;           // memory,
  localparam int DBS    = 8;           // store data,
  localparam int DBF    = 8;           // floating point
  localparam int DBV    = 16;          // and vector; powers of two
  localparam int VPL    = 7;           // log2 physical vector registers; with 64, code in groups of four waited for one
  localparam int TAGEI  = 8;           // log2 entries per slot of a TAGE table
  localparam int NDTLB  = 32;          // first-level data TLB
  localparam int NVFP   = 1;
  localparam int NVMU   = 1;
  localparam int NXL    = 0;           // log2 entries of the table that lets fetch follow two taken branches per cycle; 0: none
  localparam int NDW    = 1;           // data-side page walks at once
  localparam int MSL    = 4;           // log2 L1D misses outstanding
  localparam int MSL2   = 5;           // log2 L2 misses outstanding, for one core
`else
  localparam int DW     = 8;           // with six, loops over arrays filled 98% of the places once the ALUs shared their queues
  localparam int CW     = 8;
  localparam int NALU   = 6;
  localparam int NLD    = 3;
  localparam int RGL    = 7;
  localparam int RLL    = 9;
  localparam int PRL    = 9;
  localparam int LQL    = 7;
  localparam int SQL    = 6;
  localparam int FTQL   = 7;
  localparam int CKL    = 6;
  localparam int QINT   = 24;
  localparam int QMUL   = 24;
  localparam int QMEM   = 32;
  localparam int QSTD   = 32;
  localparam int QFP    = 48;
  localparam int QV     = 32;
  localparam int DBI    = 32;
  localparam int DBM    = 32;
  localparam int DBS    = 32;
  localparam int DBF    = 16;
  localparam int DBV    = 32;
  localparam int VPL    = 8;           // 224 free for a window of 512: with 96, vector code filled them first
  localparam int TAGEI  = 11;          // 2,048: with 1,024, a loop over text lost its branches' history to one another
  localparam int NDTLB  = 64;
  localparam int NVFP   = 2;
  localparam int NVMU   = 2;           // int8 dot products filled the one pipe that could multiply
  localparam int NDW    = 4;
  localparam int NXL    = 11;
  localparam int MSL    = 6;
  localparam int MSL2   = 6;           // memory answers after 100 cycles and gives a line every 2: that is 50 on the way
`endif
`endif
  // Clock gating and operand isolation: off unless built with GATING=1.  A block can be switched by itself here.
`ifdef CDAWG_GATING
  localparam bit GATING_EN     = 1;
`else
  localparam bit GATING_EN     = 0;
`endif
  localparam bit GATE_FP_ARITH = GATING_EN;    // fp_arith_pipe
  localparam bit GATE_VPIPE    = GATING_EN;    // vpipe: the data of each stage, and its crypto
  localparam int DWL    = $clog2(DW+1);  // bits of a number of instructions, 0 to DW
  localparam int NSH    = 16;          // registers that can have several names at once, through eliminated moves
  localparam int NMVL   = 5;           // log2 eliminated moves in flight
  localparam int NKC    = 2;           // values known at rename that a group may write to their registers there
  localparam int NMSHR  = 1 << MSL;
  localparam int GSL    = 2;           // log2 instructions in a group of the reorder buffer
  localparam int ROBL   = RGL + GSL;   // an instruction's number there: its group and its place in it
  localparam int NROB   = 1 << ROBL;
  localparam int NPR    = 1 << PRL;
  localparam int NVPR   = 1 << VPL;
  localparam int VKL    = 6;           // log2 entries of the table of vector loads that keep bytes of their old destination
  localparam int NLQ    = 1 << LQL;
  localparam int NSQ    = 1 << SQL;
  localparam int NFTQ   = 1 << FTQL;
  localparam int NCK    = 1 << CKL;
  localparam int NIB    = 1 << IBL;
  localparam int HL     = 200;         // path history bits
  localparam int NS     = 5;           // branch slots per fetch block; the last one is only for some blocks
  localparam int RASL   = 5;           // log2 return stack entries
  localparam int BSET   = 10;          // log2 sets of the branch target buffer
  localparam int BSETX  = 6;           // and of its last slot
  localparam int BTAG   = 14;

  // Queue indices carry a wrap bit so that age can be found by subtraction
  typedef logic [ROBL:0]   robid_t;
  typedef logic [LQL:0]    lqid_t;
  typedef logic [SQL:0]    sqid_t;
  typedef logic [FTQL:0]   ftqid_t;
  typedef logic [CKL:0]    ckid_t;
  typedef logic [PRL:0]    preg_t;      // top bit set: a vector register
  typedef logic [6:0]      areg_t;
  typedef logic [127:0]    vreg_t;
  typedef logic [HL-1:0]   hist_t;
  typedef logic [63:0]     xlen_t;

  function automatic logic younger(input robid_t a, input robid_t b);  // a was dispatched after b
    robid_t d;
    d = a - b;
    return (d != '0) && !d[ROBL];
  endfunction

  // physical memory map: cacheable RAM, uncached devices, and nothing anywhere else
  function automatic logic is_ram(input logic [63:0] a); return a[63:27] == 37'h10; endfunction       // 0x8000_0000, 128 MiB
  function automatic logic is_dev(input logic [63:0] a);
    return a[63:16] == 48'h0200 || a[63:26] == 38'h3 || a[63:12] == 52'h10000 || a[63:12] == 52'h10060;  // CLINT PLIC UART GPIO
  endfunction

  // address translation
  typedef struct packed {
    logic v, flt;                          // flt: the walk ended in a fault
    logic [46:0] vpn; logic [43:0] ppn; logic [2:0] lvl; logic nap, nc, d, a, g, u, x, w, r;
    logic [15:0] asid;
    logic virt; logic [13:0] vmid; logic gr, gw, gx;     // a guest's entry, and what the second stage allows
    logic frag;                            // only a part of the guest's own page
  } tlbe_t;
  // invalidate: everything, one page, one address space, or both
  typedef struct packed {logic v, va_v; logic [46:0] vpn; logic as_v; logic [15:0] asid;} tlbf_t;
  // the context of an access.  v: made by, or for, a guest; vs and gs: which stages translate.  The mode is Sv39, Sv48 or Sv57.
  typedef struct packed {
    logic on, v, vs, gs; logic [1:0] prv; logic sum, mxr, gmxr; logic [1:0] mode, gmode; logic [15:0] asid; logic [13:0] vmid;
    logic pbmte, adue, gpbmte, gadue; logic [43:0] root, groot;
    logic [1:0] pmm;                       // pointer masking: 0 off, 2 the top 7 bits, 3 the top 16
  } vctx_t;
  // pointer masking: the ignored bits copy the highest one kept, or are zero when the first stage does not translate
  function automatic logic [63:0] pm(input logic [63:0] a, input vctx_t c);
    return c.pmm == 2'd2 ? {{7{c.vs & a[56]}}, a[56:0]} : c.pmm == 2'd3 ? {{16{c.vs & a[47]}}, a[47:0]} : a;
  endfunction
  function automatic logic va_ok(input logic [63:0] a, input vctx_t c);       // canonical; or a guest physical address that fits
    if (c.vs) return c.mode == 2'd0 ? (&a[63:38] || !(|a[63:38])) : c.mode == 2'd1 ? (&a[63:47] || !(|a[63:47])) : (&a[63:56] || !(|a[63:56]));
    return c.gmode == 2'd0 ? a[63:41] == 0 : c.gmode == 2'd1 ? a[63:50] == 0 : a[63:59] == 0;
  endfunction
  function automatic logic [46:0] vmask(input logic [2:0] lvl, input logic nap);                 // page-number bits inside the page
    // spelled out: computing it with a subtraction puts a 47-bit carry chain in every TLB lookup
    return nap ? 47'hf : {11'b0, {9{lvl > 3'd3}}, {9{lvl > 3'd2}}, {9{lvl > 3'd1}}, {9{lvl > 3'd0}}};
  endfunction

  // Whether lines a and b lie in the same region that is mapped as one, which a prefetch must not leave: the next page of the program
  // can be anywhere in memory.  s: 0 a page of 4 KiB, 1 of 64 KiB, 2 of 2 MiB or more, or no translation
  function automatic logic same_span(input logic [57:0] a, b, input logic [1:0] s);
    return a[57:15] == b[57:15] && (s == 2'd2 || a[14:10] == b[14:10]) && (s != 2'd0 || a[9:6] == b[9:6]);
  endfunction

  // physical memory protection: 16 entries with 64-byte grain, so one check covers any access within a cache line
  typedef logic [15:0][7:0]  pmpcfg_t;
  typedef logic [15:0][53:0] pmpaddr_t;
  function automatic logic pmp_ok(input logic [63:0] a, input logic [1:0] prv, input logic [1:0] acc, input pmpcfg_t c, input pmpaddr_t ad);
    logic [53:0] lo, m; logic hit, done;
    pmp_ok = prv == 2'd3; lo = '0; done = 0;
    for (int i = 0; i < 16; i++) begin
      m = ad[i] ^ (ad[i] + 54'd1);
      hit = c[i][4:3] == 2'd1 ? (a[55:2] >= lo && a[55:2] < ad[i]) : c[i][4:3] == 2'd3 && ((a[55:2] ^ ad[i]) & ~m) == '0;
      if (hit && !done) begin done = 1; pmp_ok = (prv == 2'd3 && !c[i][7]) || (acc == 2'd0 ? c[i][0] : acc == 2'd1 ? c[i][1] : c[i][2]); end
      lo = ad[i];
    end
  endfunction

  typedef enum logic [2:0] {BT_COND, BT_JAL, BT_CALL, BT_RET, BT_IND, BT_ICALL} btype_t;
  typedef enum logic [3:0] {FU_ALU, FU_BR, FU_MUL, FU_DIV, FU_LD, FU_ST, FU_SYS, FU_NONE, FU_FP, FU_FDIV, FU_V} fu_t;

  // Two neighbouring stores to neighbouring places share one address operation.  The older one makes both addresses, and the other
  // store's is the higher (up) or the lower (dn) one; 2ND: the address comes with the store before
  typedef enum logic [1:0] {SP_NO, SP_UP, SP_DN, SP_2ND} stpair_t;

  typedef enum logic [5:0] {
    A_ADD, A_SUB, A_SLL, A_SRL, A_SRA, A_SLT, A_SLTU, A_XOR, A_OR, A_AND, A_LINK,
    A_SH1ADD, A_SH2ADD, A_SH3ADD, A_ANDN, A_ORN, A_XNOR, A_CLZ, A_CTZ, A_CPOP,
    A_MAX, A_MAXU, A_MIN, A_MINU, A_SEXTB, A_SEXTH, A_ZEXTH, A_ROL, A_ROR, A_ORCB, A_REV8,
    A_BCLR, A_BEXT, A_BINV, A_BSET, A_CZEQZ, A_CZNEZ, A_VSET
  } aluop_t;
  typedef enum logic [2:0] {VO_ALU, VO_PRM, VO_MUL, VO_RED, VO_VC, VO_FP, VO_FRED} vop_t;   // the first two take 2 cycles, the others 4; FRED has its own unit

  typedef enum logic [3:0] {M_MUL, M_MULH, M_MULHSU, M_MULHU, M_DIV, M_DIVU, M_REM, M_REMU,
                            M_CLMUL, M_CLMULH, M_CLMULR} mdop_t;
  typedef enum logic [4:0] {S_CSRRW, S_CSRRS, S_CSRRC, S_MRET, S_SRET, S_WFI, S_FENCE, S_FENCEI,
                            S_SFENCE, S_LR, S_SC, S_AMO, S_CBO,
                            S_VEC, S_VLD, S_VST,             // vector instruction; its element loads and stores
                            S_HFENCE, S_HLV, S_HSV} sysop_t;

  // instruction leaving the front end
  typedef struct packed {
    logic         flt;         // fetch fault
    logic         fpf;         // it is a page fault rather than an access fault
    logic         fhi;         // only the second half of the instruction faulted
    logic [31:0]  instr;
    logic         rvc;
    logic [63:0]  pc;
    ftqid_t       ftq;
    logic [3:0]   eofs;        // halfword of the block holding the end of the instruction
    logic         ptaken;      // predicted taken
    logic [63:0]  ptgt;
  } fbe_t;

  typedef struct packed {
    logic [63:0]  pc;
    logic [31:0]  instr;       // expanded instruction, for CSR fields and tracing
    logic         rvc;
    logic         mv;          // a register move; after rename: one that was done by renaming alone
    logic         smr;         // holds a shared register until it commits
    logic [1:0]   ash;         // a load that does the preceding add itself: address = ps1 + (ps5 << ash) + imm; uw: ps5 is a 32-bit value
    fu_t          fu;
    logic [5:0]   op;          // aluop_t, mdop_t, sysop_t, or branch funct3
    logic         w;           // 32-bit operation
    logic         uw;          // zero-extend the low word of rs1 first
    logic         useimm, usepc;
    logic [31:0]  imm;
    areg_t        rs1, rs2, rs3, rs4, rs5, rd;   // 32 and up: floating point; 64 and up: vector; 96: vl
    logic         rdv;         // writes rd (rd != x0)
    preg_t        ps1, ps2, ps3, ps4, ps5, pd, pold;
    logic         isv;         // a fast vector operation: one of the pieces of an instruction
    logic         first, last; // piece
    logic [2:0]   vk;          // which piece
    logic         vlst;        // vector load or store
    logic         vset;        // sets vtype to vt
    logic         vnold;       // the old destination is not read
    logic         vta, vma;    // fill tail, masked-off elements with ones
    logic         vill;
    logic [7:0]   vt;          // vtype after this instruction
    robid_t       rob;
    lqid_t        lq;
    sqid_t        sq;
    ckid_t        ck;
    ftqid_t       ftq;
    logic [3:0]   eofs;
    logic         ptaken;
    logic [63:0]  ptgt;
    btype_t       bt;
    logic [1:0]   msize;
    stpair_t      pr;
    logic         muns;
    logic         fbox;        // NaN-box a narrow load
    logic         exc;
    logic [4:0]   cause;
  } uop_t;

  // control-flow redirect to the front end
  typedef struct packed {
    logic         valid;
    logic [63:0]  pc;          // where to fetch
    ftqid_t       ftq;         // block whose prediction state is restored
    logic         istaken;     // the redirecting instruction is a taken control transfer
    btype_t       bt;
    logic [63:0]  epc;         // address of the last halfword of that instruction
  } redir_t;

  // squash everything younger than rob
  typedef struct packed {
    logic         valid;
    robid_t       rob;
  } redir_kill_t;

  typedef struct packed {
    logic         valid;
    ftqid_t       ftq;
    logic [3:0]   eofs;
    logic [63:0]  epc;
    btype_t       bt;
    logic         taken;
    logic [63:0]  tgt;
    logic         misp;
  } train_t;

  // shift a taken control transfer into the path history
  // what the reorder buffer knows about an instruction besides its uop_t
  typedef struct packed {
    logic done_a, done_b;                    // executed; store data delivered
    logic exc, replay, bnc;                  // exception; load read stale data; vector operation needs the serial unit
    logic misp, taken;                       // branches
    logic [4:0] cause, ff;                   // exception; floating-point flags
    xlen_t tval, tgt;
  } rstat_t;
  // branch target buffer entry
  typedef struct packed {
    logic v; logic [BTAG-1:0] tag; logic [3:0] ofs; btype_t bt; logic [47:0] tgt;
  } btb_t;
  // where a branch slot has its entry i in a table with a bank of 2**w entries for every slot but the last, which has 2**wx
  function automatic int slotix(input logic [2:0] s, input int i, input int w, input int wx);
    return (int'(s) << w) + (s == 3'(NS-1) ? i & ((1 << wx) - 1) : i);
  endfunction
  // L1 data cache lookup
  typedef struct packed {logic hit, wr; logic [2:0] way;} look_t;       // wr: this core may write the line
  // L1D to L2 besides requests: an answer to a probe; with the line; the line stays writable in L1
  typedef struct packed {logic ack, dat, keep;} wbk_t;
  // L2 to L1D: a line, which may be written (wr), or a probe: give up the line (inv) or only the right to write it
  typedef struct packed {logic pr, inv, wr; logic [5:0] id; logic [511:0] d;} l1r_t;
  // for the test harness: a write of the data cache by a store or atomic (ns: by the instruction at the head; z: clear the line; x: the
  // bytes past the end of the line go to line l2; two: by two stores at once), and one by the page walker
  typedef struct packed {logic v, ns, z, x, two; logic [63:0] a; logic [57:0] l2; logic [127:0] d; logic [15:0] bm; logic pv; logic [63:0] pa, pd;} memw_t;
  function automatic logic isys(input uop_t u); return u.fu == FU_SYS; endfunction
  function automatic logic isser(input uop_t u); return u.fu == FU_SYS && sysop_t'(u.op[4:0]) == S_VEC; endfunction     // vector instruction for the serial unit
  function automatic logic vlong(input uop_t u); return u.op[2:0] > 3'(VO_PRM); endfunction      // vector operation of four cycles, not two
  // a vector multiply-add that adds to its old destination (vfmacc, vmacc and the like, also widening, and the dot products): the sum
  // that adds to itself.  It reads the old destination a cycle after its other operands
  function automatic logic vlate(input uop_t u);
    return u.fu == FU_V && ((u.op == 6'(VO_FP) && u.instr[31:26] ==? 6'b1?_11??)
                            || (u.op == 6'(VO_MUL) && u.instr[31:26] inside {6'h28, 6'h2a, 6'h2c, 6'h2e, 6'h2d, 6'h2f, [6'h3c:6'h3f]}));
  endfunction
  // the same for scalar floating point.  The source that is added: 3 for a multiply-add, 2 for an add or subtract, 0 for no such source
  function automatic logic [1:0] flate(input uop_t u);
    return u.fu != FU_FP ? 2'd0 : u.instr[6:4] == 3'b100 ? 2'd3 : (u.instr[6:0] == 7'b1010011 && u.instr[31:28] == 4'b0) ? 2'd2 : 2'd0;
  endfunction
  function automatic hist_t push_hist(input hist_t h, input logic [63:0] epc, input logic [63:0] tgt);
    logic [14:0] f;
    f = epc[15:1] ^ {tgt[13:1], 2'b0} ^ {5'b0, epc[25:16]};
    return {h[HL-3:0], 2'b00} ^ HL'(f);
  endfunction
  // What a decoded group will take at most: groups of the reorder buffer, checkpoints, places in the load and the store queue, scalar
  // and vector registers, and places in the dispatch buffers for integer, memory, floating-point and vector work.  Decode counts it,
  // so that rename does not have to keep room for DW of each.
  typedef struct packed {logic [DWL-1:0] gr, br, ld, st, xr, vr, in, me, fp, ve;} need_t;
  // nothing follows these in a group of the reorder buffer: what comes next may be elsewhere, or they need its single set of fields
  function automatic logic ender(input uop_t u);
    return u.fu == FU_BR || u.bt != BT_COND || u.ptaken || u.fu == FU_SYS || (u.vset && u.last);
  endfunction
  function automatic logic isvr(input areg_t r); return r[6:5] == 2'b10; endfunction                      // a vector register
endpackage
