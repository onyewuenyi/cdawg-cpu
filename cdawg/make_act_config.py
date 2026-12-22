#!/usr/bin/env python3
"""Derive the CDAWG core's riscv-arch-test configuration from config/rv64gc/act.

Lists the extensions the core does not implement yet; remove one from MISSING when it is added.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import re, shutil
from pathlib import Path
here = Path(__file__).resolve().parent
src, dst = here.parent / "config/rv64gc/act", here / "act"
MISSING = """F D Zfa Zfh Zfhmin Zcd Zic64b Zicbom Zicbop Zicboz Zbkb Zbkx Zknh Zknd Zkne Zkt
             Sv39 Sv48 Sv57 Svade Svadu Svinval Svnapot Svpbmt Svvptc Ssccptr""".split()
PARAMS = """MUTABLE_MISA_F HW_MSTATUS_FS_DIRTY_UPDATE MUTABLE_MISA_D CACHE_BLOCK_SIZE
            FORCE_UPGRADE_CBO_INVAL_TO_FLUSH""".split()
dst.mkdir(exist_ok=True)
y = (src / "cvw-rv64gc.yaml").read_text()
y = y.replace("name: cvw-rv64gc", "name: cdawg").replace("The rv64gc configuration of Core-V Wally; RVA22S64 compliant",
                                                         "CDAWG out-of-order core built on Core-V Wally")
for e in MISSING:
    y = re.sub(rf"^  - \{{ name: {e}, .*\n", "", y, flags=re.M)
for p in PARAMS:
    y = re.sub(rf"^  {p}: .*\n", "", y, flags=re.M)
y = y.replace("MSTATUS_FS_LEGAL_VALUES: [0, 1, 2, 3]", "MSTATUS_FS_LEGAL_VALUES: [0]")
if "Sv39" in MISSING:
    y = y.replace("  # S params\n", "  # S params\n  TRAP_ON_SFENCE_VMA_WHEN_SATP_MODE_IS_READ_ONLY: false\n")
(dst / "cdawg.yaml").write_text(y)
s = (src / "sail.json").read_text()
for e in MISSING:
    s, n = re.subn(rf'(\n    "{e}": \{{[^{{}}]*?"supported": )true', r"\1false", s)
    if n != 1:
        print(f"note: {e} not switched off in sail.json ({n} matches)")
(dst / "sail.json").write_text(s)
for f in ("link.ld", "rvmodel_macros.h"):
    shutil.copy(src / f, dst / f)
t = (src / "test_config.yaml").read_text().replace("cvw-rv64gc", "cdawg")
(dst / "test_config.yaml").write_text(t)
