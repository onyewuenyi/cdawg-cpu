// operand_isolate.sv - holds the inputs of idle logic at zero, so that it does not switch
// Costs an AND gate per bit in the data path.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module operand_isolate #(parameter int W = 64, parameter bit EN = 0) (
  input  logic         en,
  input  logic [W-1:0] d,
  output logic [W-1:0] q
);
  assign q = EN ? d & {W{en}} : d;
endmodule
