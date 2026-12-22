// vpipe_pkg.sv - how a vector result is written: which elements an operation covers and what the others become
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
package vpipe_pkg;
  typedef struct packed {
    logic [1:0] ed;                          // log2 bytes of a destination element
    logic [7:0] base;                        // first element
    logic       nar, half, frac;             // writes one half of the register; which; fractional group, so the rest is tail
    logic       um, ta, ma, all;             // uses the mask; agnostic; ignores vl and mask
    logic       md, ml, one;                 // destination is a mask; by whole mask register; the instruction's only operation
    logic       e0, up;                      // only element 0; elements below off keep their value
    logic [7:0] off;
  } vctl_t;
endpackage
