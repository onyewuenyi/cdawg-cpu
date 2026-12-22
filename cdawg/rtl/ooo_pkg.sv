// ooo_pkg.sv - shared types and sizing for the CDAWG out-of-order core
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
package ooo_pkg;
  // ---- machine width and window ----
  localparam int FH     = 16;          // halfwords in a fetch block (32 bytes)
  localparam int DW     = 6;           // decode / rename / dispatch width
  localparam int CW     = 8;           // commit width
  localparam int NALU   = 4;           // integer execution pipes (0,1 also resolve branches; 2 starts divides; 3 multiplies)
  localparam int NLD    = 2;           // load pipes
  localparam int NSTD   = 2;           // store-data pipes
  localparam int ROBL   = 8;           // log2 reorder buffer entries
  localparam int PRL    = 9;           // log2 physical registers, integer and floating point together
  localparam int NAR    = 64;          // architectural registers: x0-x31, then f0-f31
  localparam int NFP    = 2;           // floating-point pipes
  localparam int LQL    = 7;           // log2 load queue entries
  localparam int SQL    = 6;           // log2 store queue entries
  localparam int FTQL   = 6;           // log2 fetch target queue entries
  localparam int CKL    = 6;           // log2 branch checkpoints
  localparam int IBL    = 6;           // log2 instruction buffer entries
  localparam int NROB   = 1 << ROBL;
  localparam int NPR    = 1 << PRL;
  localparam int NLQ    = 1 << LQL;
  localparam int NSQ    = 1 << SQL;
  localparam int NFTQ   = 1 << FTQL;
  localparam int NCK    = 1 << CKL;
  localparam int NIB    = 1 << IBL;
  localparam int HL     = 200;         // path history bits
  localparam int NS     = 4;           // branch slots per fetch block
  localparam int RASL   = 5;           // log2 return stack entries
  localparam int NMSHR  = 16;          // L1D misses outstanding
  localparam int MSL    = 4;

  // Queue indices carry a wrap bit so that age can be found by subtraction
  typedef logic [ROBL:0]   robid_t;
  typedef logic [LQL:0]    lqid_t;
  typedef logic [SQL:0]    sqid_t;
  typedef logic [FTQL:0]   ftqid_t;
  typedef logic [CKL:0]    ckid_t;
  typedef logic [PRL-1:0]  preg_t;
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

  typedef enum logic [2:0] {BT_COND, BT_JAL, BT_CALL, BT_RET, BT_IND, BT_ICALL} btype_t;
  typedef enum logic [3:0] {FU_ALU, FU_BR, FU_MUL, FU_DIV, FU_LD, FU_ST, FU_SYS, FU_NONE, FU_FP, FU_FDIV} fu_t;

  typedef enum logic [5:0] {
    A_ADD, A_SUB, A_SLL, A_SRL, A_SRA, A_SLT, A_SLTU, A_XOR, A_OR, A_AND, A_LINK,
    A_SH1ADD, A_SH2ADD, A_SH3ADD, A_ANDN, A_ORN, A_XNOR, A_CLZ, A_CTZ, A_CPOP,
    A_MAX, A_MAXU, A_MIN, A_MINU, A_SEXTB, A_SEXTH, A_ZEXTH, A_ROL, A_ROR, A_ORCB, A_REV8,
    A_BCLR, A_BEXT, A_BINV, A_BSET, A_CZEQZ, A_CZNEZ
  } aluop_t;

  typedef enum logic [3:0] {M_MUL, M_MULH, M_MULHSU, M_MULHU, M_DIV, M_DIVU, M_REM, M_REMU,
                            M_CLMUL, M_CLMULH, M_CLMULR} mdop_t;
  typedef enum logic [3:0] {S_CSRRW, S_CSRRS, S_CSRRC, S_MRET, S_SRET, S_WFI, S_FENCE, S_FENCEI,
                            S_SFENCE, S_LR, S_SC, S_AMO} sysop_t;

  // instruction leaving the front end
  typedef struct packed {
    logic         flt;         // instruction access fault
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
    fu_t          fu;
    logic [5:0]   op;          // aluop_t, mdop_t, sysop_t, or branch funct3
    logic         w;           // 32-bit operation
    logic         uw;          // zero-extend the low word of rs1 first
    logic         useimm, usepc;
    logic [31:0]  imm;
    logic [5:0]   rs1, rs2, rs3, rd;   // bit 5 selects the floating-point registers
    logic         rdv;         // writes rd (rd != x0)
    preg_t        ps1, ps2, ps3, pd, pold;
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
    logic         muns;
    logic         fbox;        // NaN-box a narrow load
    logic         exc;
    logic [3:0]   cause;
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
  function automatic hist_t push_hist(input hist_t h, input logic [63:0] epc, input logic [63:0] tgt);
    logic [14:0] f;
    f = epc[15:1] ^ {tgt[13:1], 2'b0} ^ {5'b0, epc[25:16]};
    return {h[HL-3:0], 2'b00} ^ HL'(f);
  endfunction
endpackage
