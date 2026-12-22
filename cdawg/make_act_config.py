#!/usr/bin/env python3
"""Derive the CDAWG core's riscv-arch-test configuration from config/rv64gc/act.

Lists the extensions the core does not implement yet; remove one from MISSING when it is added.
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import re, shutil
from pathlib import Path
here = Path(__file__).resolve().parent
src, dst = here.parent / "config/rv64gc/act", here / "act"
MISSING = "Zbkb Zbkx Zknh Zknd Zkne".split()
ADDED = {"Zabha": "1.0.0", "Zawrs": "1.0.0", "Zimop": "1.0.0", "Zcmop": "1.0.0", "H": "1.0.0",
         "Smmpm": "1.0.0", "Smnpm": "1.0.0", "Ssnpm": "1.0.0", "Smstateen": "1.0.0", "Ssstateen": "1.0.0", "Sscofpmf": "1.0.0",
         "Shcounterenw": "1.0.0", "Shgatpa": "1.0.0", "Shtvala": "1.0.0", "Shvsatpa": "1.0.0", "Shvstvala": "1.0.0", "Shvstvecd": "1.0.0"}      # beyond Wally's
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
# hypervisor: Sv39x4, Sv48x4 and Sv57x4, 14-bit VMID, no guest external interrupts, xtinst zero except for guest page-table accesses
y = y.replace("VSSTATUS_VS_EXISTS: false", "VSSTATUS_VS_EXISTS: true")
VST = "ILLEGAL_INSTRUCTION VIRTUAL_INSTRUCTION".split()
VSV = "BREAKPOINT INSTRUCTION_ACCESS_FAULT INSTRUCTION_MISALIGNED INSTRUCTION_PAGE_FAULT LOAD_ACCESS_FAULT LOAD_MISALIGNED LOAD_PAGE_FAULT STORE_AMO_ACCESS_FAULT STORE_AMO_MISALIGNED STORE_AMO_PAGE_FAULT".split()
TIN = """BREAKPOINT FINAL_INSTRUCTION_GUEST_PAGE_FAULT FINAL_LOAD_GUEST_PAGE_FAULT FINAL_STORE_AMO_GUEST_PAGE_FAULT INSTRUCTION_ADDRESS_MISALIGNED
  LOAD_ACCESS_FAULT LOAD_ADDRESS_MISALIGNED LOAD_PAGE_FAULT MCALL SCALL STORE_AMO_ACCESS_FAULT STORE_AMO_ADDRESS_MISALIGNED STORE_AMO_PAGE_FAULT
  UCALL VIRTUAL_INSTRUCTION VSCALL""".split()
hyp = ["MUTABLE_MISA_H: false", "VSXLEN: [64]", "VUXLEN: [64]", "VMID_WIDTH: 14", "VS_MODE_ENDIANNESS: little", "VU_MODE_ENDIANNESS: little",
       "GSTAGE_MODE_BARE: true", "VSSTAGE_MODE_BARE: true", "VSTVEC_MODES: [0, 1]", "IGNORE_INVALID_VSATP_MODE_WRITES_WHEN_V_EQ_ZERO: true",
       "NUM_EXTERNAL_GUEST_INTERRUPTS: 0", "REPORT_GPA_IN_HTVAL_ON_GUEST_PAGE_FAULT: true", "REPORT_GPA_IN_TVAL_ON_INSTRUCTION_GUEST_PAGE_FAULT: true",
       "REPORT_GPA_IN_TVAL_ON_INTERMEDIATE_GUEST_PAGE_FAULT: true", "REPORT_GPA_IN_TVAL_ON_LOAD_GUEST_PAGE_FAULT: true",
       "REPORT_GPA_IN_TVAL_ON_STORE_AMO_GUEST_PAGE_FAULT: true", "TRAP_ON_ECALL_FROM_VS: true", "HCOUNTENABLE_EN: [" + ", ".join(["true"] * 32) + "]"]
hyp += ["HSTATEEN_ENVCFG_TYPE: rw", "MSTATEEN_ENVCFG_TYPE: rw"] + [f"SUPPORTED_PMLEN_{e}: [0, 7, 16]" for e in ("SMMPM", "SMNPM", "SSNPM")]
hyp += [f"REPORT_ENCODING_IN_VSTVAL_ON_{e}: true" for e in VST] + [f"REPORT_VA_IN_VSTVAL_ON_{e}: true" for e in VSV]
hyp += [f"SV{n}{k}_TRANSLATION: true" for n in (39, 48, 57) for k in ("_VSMODE", "X4")] + [f'TINST_VALUE_ON_{e}: "always zero"' for e in TIN]
y = y.rstrip("\n") + "\n  # H params\n" + "".join(f"  {h}\n" for h in hyp)
def deleg(y, name, on):
    def f(m):
        v = re.findall(r"true|false", m[2])
        for b in on: v[b] = "true"
        return m[1] + "[" + ", ".join(v) + "]"
    y, n = re.subn(rf"(  {name}:\s*)\[([^\]]*)\]", f, y); assert n == 1, name
    return y
y = deleg(deleg(y, "MEDELEG_DELEGATABLE", (10, 20, 21, 22, 23)), "MIDELEG_DELEGATABLE", (2, 6, 10, 13))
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
    s, n = re.subn(rf'(\n +"{e}": \{{[^{{}}]*?"supported": )false', r"\1true", s); assert n == 1, e
# state enables: only the envcfg bit besides SE.  Counter events: the core numbers them 0x101 up, and fences are the first.
s, n = re.subn(r'("[mh]stateen0": \{[^}]*"ENVCFG": )"CSRBit_ReadOnlyZero"', r'\1"CSRBit_Writable"', s); assert n == 2
s, n = re.subn(r'"event_selectors": \[\]', '"event_selectors": [{"event": "EV_FENCE", "selector": {"len": 64, "value": "0x101"}}]', s); assert n == 1
# hypervisor
for k, v in (('"value": "0x0000_0000_0000_b3FE"', '"value": "0x0000_0000_00F0_b7FE"'), ('"geilen": 63', '"geilen": 0'),
             ('"value": "0x0000_0000_0000_0222"', '"value": "0x0000_0000_0000_2222"')):
    assert s.count(k) == 1, k
    s = s.replace(k, v)
s, n = re.subn(r'("hcounteren_writable_bits": \{\s*"len": 32,\s*"value": )"0x0"', r'\1"0xFFFF_FFFF"', s); assert n == 1
s, n = re.subn(r'("(?:virtual_instruction|(?:load|samo|fetch)_guest_page_fault)": )false', r"\1true", s); assert n == 4
s, n = re.subn(r'("vstvec": \{[^{}]*"direct": \{\s*"supported": )false([^{}]*\},\s*"vectored": \{\s*"supported": )false', r"\1true\2true", s); assert n == 1
s = re.sub(r'("transformed_instruction": \{)([^}]*)', lambda m: m[1] + m[2].replace("true", "false"), s)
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
m = (dst / "rvmodel_macros.h").read_text()
i = m.rindex("#endif")
(dst / "rvmodel_macros.h").write_text(m[:i] + """// counter-overflow tests: count fences
#define RVMODEL_HPM_COUNTER 3
#define RVMODEL_MHPMEVENT_VAL 0x101
#define RVMODEL_MHPMEVENT_CODE(_R1, _R2) \\
    fence

""" + m[i:])
