// decoder.sv - RV64IMAFD_Zfh_Zfa_Zba_Zbb_Zbc_Zbs_Zicond_Zicsr_Zifencei decoder (compressed forms are expanded first)
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module decoder import ooo_pkg::*; (
  input  fbe_t        f,
  input  logic [31:0] i,        // expanded instruction
  input  logic        ill,      // illegal compressed encoding
  input  logic [1:0]  fs,       // mstatus.FS
  input  logic [2:0]  frm,
  output uop_t        u
);
  wire [6:0] op = i[6:0];
  wire [2:0] f3 = i[14:12];
  wire [6:0] f7 = i[31:25];
  wire [31:0] immI = {{20{i[31]}}, i[31:20]};
  wire [31:0] immS = {{20{i[31]}}, i[31:25], i[11:7]};
  wire [31:0] immB = {{20{i[31]}}, i[7], i[30:25], i[11:8], 1'b0};
  wire [31:0] immU = {i[31:12], 12'b0};
  logic bad, r1, r2, r3, rd, f1, f2, fd, fpill;
  fp_illegal fpl(.i, .fs, .frm, .ill(fpill));

  function automatic logic lnk(input logic [4:0] r); return r == 5'd1 || r == 5'd5; endfunction

  always_comb begin
    u = '0; bad = 0; r1 = 0; r2 = 0; r3 = 0; rd = 0; f1 = 0; f2 = 0; fd = 0;
    u.pc = f.pc; u.instr = i; u.rvc = f.rvc; u.ftq = f.ftq; u.eofs = f.eofs; u.ptaken = f.ptaken; u.ptgt = f.ptgt;
        u.fu = FU_ALU; u.op = 6'(A_ADD); u.bt = BT_COND;
    case (op)
      7'b0110111: begin rd = 1; u.useimm = 1; u.imm = immU; end                          // lui: x0 + imm
      7'b0010111: begin rd = 1; u.useimm = 1; u.usepc = 1; u.imm = immU; end             // auipc
      7'b1101111: begin rd = 1; u.op = 6'(A_LINK); u.bt = lnk(i[11:7]) ? BT_CALL : BT_JAL; end
      7'b1100111: begin rd = 1; r1 = 1; u.fu = FU_BR; u.op = 6'd8; u.imm = immI; bad = f3 != 0;
                        u.bt = lnk(i[11:7]) ? BT_ICALL : lnk(i[19:15]) ? BT_RET : BT_IND; end
      7'b1100011: begin r1 = 1; r2 = 1; u.fu = FU_BR; u.op = {3'b0, f3}; u.imm = immB; bad = f3[2:1] == 2'b01; end
      7'b0000011: begin r1 = 1; rd = 1; u.fu = FU_LD; u.msize = f3[1:0]; u.muns = f3[2]; u.imm = immI; bad = f3 == 3'b111; end
      7'b0100011: begin r1 = 1; r2 = 1; u.fu = FU_ST; u.msize = f3[1:0]; u.imm = immS; bad = f3[2]; end
      7'b0010011, 7'b0011011: begin
        r1 = 1; rd = 1; u.useimm = 1; u.imm = immI; u.w = op[3];
        case (f3)
          3'b000: u.op = 6'(A_ADD);
          3'b010: begin u.op = 6'(A_SLT);  bad = u.w; end
          3'b011: begin u.op = 6'(A_SLTU); bad = u.w; end
          3'b100: begin u.op = 6'(A_XOR);  bad = u.w; end
          3'b110: begin u.op = 6'(A_OR);   bad = u.w; end
          3'b111: begin u.op = 6'(A_AND);  bad = u.w; end
          3'b001: begin
            u.imm = {26'b0, i[25:20]};
            if (i[31:26] == 6'b000000 && !(u.w && i[25])) u.op = 6'(A_SLL);
            else if (u.w && i[31:26] == 6'b000010) begin u.op = 6'(A_SLL); u.w = 0; u.uw = 1; end   // slli.uw
            else if (i[31:26] == 6'b001010 && !u.w) u.op = 6'(A_BSET);
            else if (i[31:26] == 6'b010010 && !u.w) u.op = 6'(A_BCLR);
            else if (i[31:26] == 6'b011010 && !u.w) u.op = 6'(A_BINV);
            else if (i[31:25] == 7'b0110000) case (i[24:20])
              5'd0: u.op = 6'(A_CLZ);
              5'd1: u.op = 6'(A_CTZ);
              5'd2: u.op = 6'(A_CPOP);
              5'd4: begin u.op = 6'(A_SEXTB); bad = u.w; end
              5'd5: begin u.op = 6'(A_SEXTH); bad = u.w; end
              default: bad = 1;
            endcase else bad = 1;
          end
          3'b101: begin
            u.imm = {26'b0, i[25:20]};
            if (i[31:26] == 6'b000000 && !(u.w && i[25])) u.op = 6'(A_SRL);
            else if (i[31:26] == 6'b010000 && !(u.w && i[25])) u.op = 6'(A_SRA);
            else if (i[31:26] == 6'b011000 && !(u.w && i[25])) u.op = 6'(A_ROR);
            else if (i[31:26] == 6'b010010 && !u.w) u.op = 6'(A_BEXT);
            else if (i[31:20] == 12'h287 && !u.w) u.op = 6'(A_ORCB);
            else if (i[31:20] == 12'h6b8 && !u.w) u.op = 6'(A_REV8);
            else bad = 1;
          end
        endcase
      end
      7'b0110011, 7'b0111011: begin
        r1 = 1; r2 = 1; rd = 1; u.w = op[3];
        case ({f7, f3})
          {7'h00, 3'd0}: u.op = 6'(A_ADD);
          {7'h20, 3'd0}: u.op = 6'(A_SUB);
          {7'h00, 3'd1}: u.op = 6'(A_SLL);
          {7'h00, 3'd2}: begin u.op = 6'(A_SLT);  bad = u.w; end
          {7'h00, 3'd3}: begin u.op = 6'(A_SLTU); bad = u.w; end
          {7'h00, 3'd4}: begin u.op = 6'(A_XOR);  bad = u.w; end
          {7'h00, 3'd5}: u.op = 6'(A_SRL);
          {7'h20, 3'd5}: u.op = 6'(A_SRA);
          {7'h00, 3'd6}: begin u.op = 6'(A_OR);   bad = u.w; end
          {7'h00, 3'd7}: begin u.op = 6'(A_AND);  bad = u.w; end
          {7'h20, 3'd4}: begin u.op = 6'(A_XNOR); bad = u.w; end
          {7'h20, 3'd6}: begin u.op = 6'(A_ORN);  bad = u.w; end
          {7'h20, 3'd7}: begin u.op = 6'(A_ANDN); bad = u.w; end
          {7'h10, 3'd2}: begin u.op = 6'(A_SH1ADD); u.uw = u.w; u.w = 0; end
          {7'h10, 3'd4}: begin u.op = 6'(A_SH2ADD); u.uw = u.w; u.w = 0; end
          {7'h10, 3'd6}: begin u.op = 6'(A_SH3ADD); u.uw = u.w; u.w = 0; end
          {7'h04, 3'd0}: begin u.op = 6'(A_ADD); bad = !u.w; u.uw = 1; u.w = 0; end        // add.uw
          {7'h04, 3'd4}: begin u.op = 6'(A_ZEXTH); bad = !u.w || i[24:20] != 0; end        // zext.h
          {7'h30, 3'd1}: u.op = 6'(A_ROL);
          {7'h30, 3'd5}: u.op = 6'(A_ROR);
          {7'h05, 3'd4}: begin u.op = 6'(A_MIN);  bad = u.w; end
          {7'h05, 3'd5}: begin u.op = 6'(A_MINU); bad = u.w; end
          {7'h05, 3'd6}: begin u.op = 6'(A_MAX);  bad = u.w; end
          {7'h05, 3'd7}: begin u.op = 6'(A_MAXU); bad = u.w; end
          {7'h24, 3'd1}: begin u.op = 6'(A_BCLR); bad = u.w; end
          {7'h24, 3'd5}: begin u.op = 6'(A_BEXT); bad = u.w; end
          {7'h34, 3'd1}: begin u.op = 6'(A_BINV); bad = u.w; end
          {7'h14, 3'd1}: begin u.op = 6'(A_BSET); bad = u.w; end
          {7'h07, 3'd5}: begin u.op = 6'(A_CZEQZ); bad = u.w; end
          {7'h07, 3'd7}: begin u.op = 6'(A_CZNEZ); bad = u.w; end
          {7'h05, 3'd1}: begin u.fu = FU_MUL; u.op = 6'(M_CLMUL);  bad = u.w; end
          {7'h05, 3'd2}: begin u.fu = FU_MUL; u.op = 6'(M_CLMULR); bad = u.w; end
          {7'h05, 3'd3}: begin u.fu = FU_MUL; u.op = 6'(M_CLMULH); bad = u.w; end
          default: if (f7 == 7'h01) begin
            u.fu = f3[2] ? FU_DIV : FU_MUL; u.op = {3'b0, f3}; bad = u.w && (f3 inside {3'd1, 3'd2, 3'd3});
          end else bad = 1;
        endcase
      end
      7'b1010111: begin                                                             // vector; legality is checked at the head
        u.fu = FU_SYS; u.op = 6'(S_VEC);
        case (f3)
          3'b111: begin rd = 1; r1 = i[31:30] != 2'b11; r2 = i[31:30] == 2'b10; bad = i[31:30] == 2'b10 && i[29:25] != 0; end
          3'b100, 3'b110: r1 = 1;
          3'b010: rd = i[31:26] == 6'h10;
          3'b101: begin r1 = 1; f1 = 1; end
          3'b001: begin rd = i[31:26] == 6'h10; fd = 1; end
          default: ;
        endcase
      end
      7'b1110111: if (f3 == 3'b010) begin u.fu = FU_SYS; u.op = 6'(S_VEC); end else bad = 1;       // vector crypto
      7'b0000111, 7'b0100111: if (f3 == 3'd0 || f3 >= 3'd5) begin
        u.fu = FU_SYS; u.op = 6'(S_VEC); r1 = 1; r2 = i[27:26] == 2'b10;
      end else if (!i[5]) begin r1 = 1; rd = 1; fd = 1; u.fu = FU_LD; u.msize = f3[1:0]; u.fbox = 1; u.imm = immI; bad = fpill; end
      else begin r1 = 1; r2 = 1; f2 = 1; u.fu = FU_ST; u.msize = f3[1:0]; u.imm = immS; bad = fpill; end
      7'b1000011, 7'b1000111, 7'b1001011, 7'b1001111: begin
        r1 = 1; r2 = 1; r3 = 1; rd = 1; f1 = 1; f2 = 1; fd = 1; u.fu = FU_FP; bad = fpill; end
      7'b1010011: begin
        u.fu = i[31:27] inside {5'b00011, 5'b01011} ? FU_FDIV : FU_FP; bad = fpill;
        rd = 1; fd = !(i[31:27] inside {5'b10100, 5'b11000, 5'b11100});             // compares, converts and moves to integer
        r1 = !(i[31:27] == 5'b11110 && i[20]); f1 = !(i[31:27] inside {5'b11010, 5'b11110});   // fli reads nothing
        r2 = i[31:27] inside {5'b00000, 5'b00001, 5'b00010, 5'b00011, 5'b00100, 5'b00101, 5'b10100}; f2 = 1;
      end
      7'b0001111: begin u.fu = FU_SYS; u.op = (f3 == 1) ? 6'(S_FENCEI) : 6'(S_FENCE); bad = f3[2:1] != 0;
                        if (f3 == 3'd2) begin u.op = 6'(S_CBO); r1 = 1; bad = i[11:7] != 0 || !(i[31:20] inside {12'd0, 12'd1, 12'd2, 12'd4}); end end
      7'b0101111: begin
        u.fu = FU_SYS; r1 = 1; r2 = 1; rd = 1; u.msize = f3[1:0]; u.op = 6'(S_AMO); bad = f3[2];
        case (i[31:27])
          5'b00010: begin u.op = 6'(S_LR); r2 = 0; if (i[24:20] != 0 || !f3[1]) bad = 1; end
          5'b00011: begin u.op = 6'(S_SC); if (!f3[1]) bad = 1; end
          5'b00001, 5'b00000, 5'b00100, 5'b01100, 5'b01000, 5'b10000, 5'b10100, 5'b11000, 5'b11100: ;
          default: bad = 1;
        endcase
      end
      7'b1110011: begin
        u.fu = FU_SYS;
        case (f3)
          3'b000: case (i)
            32'h00000073: begin u.fu = FU_NONE; u.exc = 1; u.cause = 5'd8; end         // ecall; the mode is added at commit
            32'h00100073: begin u.fu = FU_NONE; u.exc = 1; u.cause = 5'd3; end
            32'h30200073: u.op = 6'(S_MRET);
            32'h10200073: u.op = 6'(S_SRET);
            32'h10500073: u.op = 6'(S_WFI);
            32'h00d00073, 32'h01d00073: u.fu = FU_ALU;                                 // wrs.nto, wrs.sto: end the wait at once
            default: if (((f7 == 7'h09 || f7 == 7'h0b) && i[11:7] == 0) || i == 32'h18000073 || i == 32'h18100073) begin u.op = 6'(S_SFENCE); r1 = f7 != 7'h0c; r2 = r1; end
                     else if (f7 inside {7'h11, 7'h13, 7'h31, 7'h33} && i[11:7] == 0) begin u.op = 6'(S_HFENCE); r1 = 1; r2 = 1; end else bad = 1;
          endcase
          3'b100: if (!i[31]) begin                                                  // hypervisor loads and stores
            r1 = 1; r2 = i[25]; rd = !i[25]; u.msize = i[27:26]; u.op = i[25] ? 6'(S_HSV) : 6'(S_HLV);
            bad = i[31:28] != 4'b0110 || (i[25] ? i[11:7] != 0 : !(i[24:20] == 0 || (i[24:20] == 5'd1 && i[27:26] != 2'd3) || (i[24:20] == 5'd3 && i[27:26] inside {2'd1, 2'd2})));
          end else begin                                                             // may-be operations write zero
            u.fu = FU_ALU; u.op = 6'(A_ADD); u.useimm = 1; rd = 1; bad = !i[31] || i[29:28] != 0 || !(i[25] || i[25:22] == 4'b0111); end
          default: begin r1 = !f3[2]; rd = 1;
            u.op = (f3[1:0] == 1) ? 6'(S_CSRRW) : (f3[1:0] == 2) ? 6'(S_CSRRS) : 6'(S_CSRRC); end
        endcase
      end
      default: bad = 1;
    endcase
    if (bad || ill || f.flt) begin
      u.fu = FU_NONE; u.exc = 1; u.cause = f.flt ? (f.fpf ? 5'd12 : 5'd1) : 5'd2; r1 = 0; r2 = 0; r3 = 0; rd = 0;
      u.imm = f.flt ? {30'b0, f.fhi, 1'b0} : f.rvc ? {16'b0, f.instr[15:0]} : f.instr;     // the encoding, for tval
    end
    u.first = 1; u.last = 1;
    u.rs1 = r1 ? {1'b0, f1, i[19:15]} : '0;
    u.rs2 = r2 ? {1'b0, f2, i[24:20]} : '0;
    u.rs3 = r3 ? {2'b01, i[31:27]} : '0;
    // fadd rd, rd, rs: the pipe can take its second source late (flate), so the sum that adds to itself goes there.  The result is the same
    if (op == 7'b1010011 && i[31:27] == 5'b0 && i[19:15] == i[11:7] && i[24:20] != i[11:7]) begin u.rs1 = {2'b01, i[24:20]}; u.rs2 = {2'b01, i[19:15]}; end
    u.rdv = rd && (fd || i[11:7] != 0);
    u.rd  = u.rdv ? {1'b0, fd, i[11:7]} : '0;
    // register moves, which rename may do by itself: addi rd,rs,0; add with x0, put in rs1; fsgnj.d rd,rs,rs
    if (op == 7'b0110011 && {f7, f3} == 10'b0 && i[19:15] == 0) begin u.rs1 = u.rs2; u.rs2 = '0; end
    u.mv = u.rdv && ((op == 7'b0010011 && f3 == 0 && i[31:20] == 0) || (op == 7'b0110011 && {f7, f3} == 10'b0 && u.rs2 == 0)
                     || (op == 7'b1010011 && {f7, f3} == {7'b0010001, 3'b000} && i[24:20] == i[19:15]));
  end
endmodule
