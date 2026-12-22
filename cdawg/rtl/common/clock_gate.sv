// clock_gate.sv - clock-gating cell with test enable, for ASIC builds; wraps Wally's clockgate, which a library cell can replace
// en has to settle before the rising edge of clk: the latch inside is open while clk is low.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module clock_gate (
  input  logic clk, en,
  input  logic test_en,                        // keeps the clock running during scan
  output logic gclk
);
  clockgate icg(.clk, .en(en | test_en), .gclk);
endmodule
