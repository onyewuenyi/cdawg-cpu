# irqpass.py - for vflow.py and vrand.py when run_irq.sh interrupts their programs (IRQ=1).  Their trap handlers are for exceptions, so
# interrupts go on to the handler that was there before: its address is stored 8 bytes in front of the one in mtvec (irq_handler.S)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
import os
IRQ = os.environ.get("IRQ") == "1"
# at the start of the program; Sail, which runs it too, has no handler there
FIRST = " csrr t1, mtvec; beqz t1, begin; andi t1, t1, -4; ld t1, -8(t1); la t0, before; sd t1, 0(t0)\nbegin:" if IRQ else ""
# after the label of the handler, which finds all registers as they were; t4 waits in mtval2
TRAP = (" csrw 0x34b, t4; csrr t4, mcause; bltz t4, 1f; csrr t4, 0x34b; j 2f\n"
        "1: csrr t4, 0x34b; csrw mtval, t0; la t0, before; ld t0, 0(t0); jr t0\n2:") if IRQ else ""
BEFORE = "before: .dword 0\n" if IRQ else ""                           # among the data
