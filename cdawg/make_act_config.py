#!/usr/bin/env python3
"""Derive the CDAWG core's riscv-arch-test configuration from config/rv64gc/act.

Lists the extensions the core does not implement yet; remove one from MISSING when it is added.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import re, shutil
from pathlib import Path
here = Path(__file__).resolve().parent
src, dst = here.parent / "config/rv64gc/act", here / "act"
MISSING = "Zbkb Zbkx Zknh Zknd Zkne".split()
ADDED = {"Zabha": "1.0.0", "Zawrs": "1.0.0", "Zimop": "1.0.0", "Zcmop": "1.0.0"}      # beyond Wally's
PARAMS = []
dst.mkdir(exist_ok=True)
y = (src / "cvw-rv64gc.yaml").read_text()
y = y.replace("name: cvw-rv64gc", "name: cdawg").replace("The rv64gc configuration of Core-V Wally; RVA22S64 compliant",
                                                         "CDAWG out-of-order core built on Core-V Wally")
for e in MISSING:
    y = re.sub(rf"^  - \{{ name: {e}, .*\n", "", y, flags=re.M)
# vector: 128-bit registers, 64-bit elements
VEC = "V Zve32x Zve32f Zve64x Zve64f Zve64d Zvfh Zvfhmin Zvbb Zvbc Zvkb Zvkg Zvkned Zvknha Zvknhb Zvksed Zvksh Zvl32b Zvl64b Zvl128b".split()
y, n = re.subn(r"^(  - \{ name: Zicsr, .*\n)", r"\1" + "".join(f'  - {{ name: {e}, version: "= 1.0.0" }}\n' for e in VEC), y, flags=re.M)
assert n == 1
y = re.sub(r"^(  - \{ name: Zicsr, .*\n)", r"\1" + "".join(f'  - {{ name: {e}, version: "= {v}" }}\n' for e, v in ADDED.items()), y, flags=re.M)
y = y.replace("  CACHE_BLOCK_SIZE: 64\n", "  CACHE_BLOCK_SIZE: 64\n  ZAWRS_NTO_IS_NOP: true\n")
y = y.replace("FORCE_UPGRADE_CBO_INVAL_TO_FLUSH: false", "FORCE_UPGRADE_CBO_INVAL_TO_FLUSH: true")
y = y.replace("MSTATUS_VS_LEGAL_VALUES: [0]", """MSTATUS_VS_LEGAL_VALUES: [0, 1, 2, 3]
  VLEN: 128
  ELEN: 64
  SEW_MIN: 8
  FOLLOW_VTYPE_RESET_RECOMMENDATION: true
  HW_MSTATUS_VS_DIRTY_UPDATE: precise
  SUPPORT_FRACTIONAL_LMUL_BEYOND_REQUIRED: "no_unrequired_supported"
  VILL_SET_ON_RESERVED_VTYPE: true
  RESERVED_VSET_X0X0_VILL_SET: "always"
  VECTOR_LS_INDEX_MAX_EEW: "XLEN"
  VECTOR_FF_UPDATE_PAST_TRIM: "update_none"
  VECTOR_FF_SEG_EXCEPTION_PARTIAL_LOAD: "no_subsegment_loaded"
  VECTOR_LS_MISALIGNED_LEGAL: true
  VECTOR_LOAD_PAST_TRAP: false
  VECTOR_LOAD_SEG_FF_OVERWRITE_ELEMENTS_AFTER_FAULT: "no_overwrite"
  VECTOR_LS_SEG_PARTIAL_ACCESS: false
  LEGAL_VSTART: "1_stride"
  VECTOR_LS_WHOLEREG_MISALIGNED_LEGAL: true
  VECTOR_FF_NO_EXCEPTION_TRIM: false
  RESERVED_VSET_X0X0_VLMAX_CHANGE: "always"
  RVV_VL_WHEN_AVL_LT_DOUBLE_VLMAX: VLMAX
  VFREDUSUM_NAN: "no_change"
  VFREDUSUM_NODE_ROUNDING_BEHAVIOR: "SEW_precision"
  VFREDUSUM_INACTIVE_NODE_ELEMENT_BEHAVIOR: "additive_identity"
  VFREDUSUM_FINAL_NODE_ELEMENT_BEHAVIOR: "additive_identity"
  VSSTATUS_VS_EXISTS: false
  MUTABLE_MISA_V: false
  IMPRECISE_VECTOR_TRAP_SETTABLE: false""")
for p in PARAMS:
    y = re.sub(rf"^  {p}: .*\n", "", y, flags=re.M)
if "Sv39" in MISSING:
    y = y.replace("  # S params\n", "  # S params\n  TRAP_ON_SFENCE_VMA_WHEN_SATP_MODE_IS_READ_ONLY: false\n")
# this is not Wally, so the identification registers read as zero (not assigned)
y = re.sub(r"^  (ARCH_ID_VALUE|IMP_ID_VALUE): .*\n", "", y, flags=re.M)
for k in ("MARCHID_IMPLEMENTED", "MIMPID_IMPLEMENTED"):
    assert f"{k}: true" in y
    y = y.replace(f"{k}: true", f"{k}: false")
y = re.sub(r"^  (VENDOR_ID_BANK|VENDOR_ID_OFFSET): .*$", r"  \1: 0x0", y, flags=re.M)
(dst / "cdawg.yaml").write_text(y)
s = (src / "sail.json").read_text()
for e in MISSING:
    s, n = re.subn(rf'(\n    "{e}": \{{[^{{}}]*?"supported": )true', r"\1false", s)
    if n != 1:
        print(f"note: {e} not switched off in sail.json ({n} matches)")
s, n = re.subn(r'"support_level": "Disabled"', '"support_level": "Full"', s); assert n == 1
for e in ADDED:
    s, n = re.subn(rf'(\n    "{e}": \{{[^{{}}]*?"supported": )false', r"\1true", s); assert n == 1, e
s = re.sub(r'("[ns]to": \{\s*"is_nop": )false', r"\1true", s)
# pages marked uncached: no atomics or cbo.zero, and misaligned accesses fault
unc = """{ "Some": { "coherent": true, "executable": true, "readable": true, "writable": true,
        "misaligned_exceptions": { "load_store": { "Some": "AccessFault" }, "vector": { "Some": "AccessFault" }, "amo": "AccessFault", "lrsc": "AccessFault" },
        "atomic_support": "AMONone", "misaligned_atomicity_granule_size_exp": 0, "vector_misaligned_atomicity_granule_size_exp": 0,
        "reservability": "RsrvNone", "supports_cbo_zero": false, "supports_pte_read": true, "supports_pte_write": true } }"""
s, n = re.subn(r'("(?:nc|io)_overrides": )\{ "None": null \}', lambda m: m[1] + unc, s); assert n == 2
for e in "Zvfh Zvfhmin Zvbb Zvbc Zvkb Zvkg Zvkned Zvknha Zvknhb Zvksed Zvksh".split():
    s, n = re.subn(rf'(\n    "{e}": \{{[^{{}}]*?"supported": )false', r"\1true", s); assert n == 1, e
s, n = re.subn(r'"vs_legal_states": "[A-Za-z_]*"', '"vs_legal_states": "ExtContext_FourState"', s); assert n == 1
s, n = re.subn(r'"vlen_exp": \d+', '"vlen_exp": 7', s); assert n == 1
for k in ("vendorid", "archid", "impid"):
    s, n = re.subn(rf'"{k}": \d+', f'"{k}": 0', s)
    assert n == 1, k
(dst / "sail.json").write_text(s)
for f in ("link.ld", "rvmodel_macros.h"):
    shutil.copy(src / f, dst / f)
t = (src / "test_config.yaml").read_text().replace("cvw-rv64gc", "cdawg")
(dst / "test_config.yaml").write_text(t)
