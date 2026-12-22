// rvcexp.sv - compressed-instruction expansion, using Wally's decompressor
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module rvcexp import cvw::*; (input logic [31:0] i, output logic [31:0] o, output logic ill);
  `include "config.vh"
  `include "parameter-defs.vh"
  decompress #(P) d(.InstrRawD(i), .InstrD(o), .IllegalCompInstrD(ill));
endmodule
