#!/usr/bin/env python3
"""Name the instruction behind a run_vrandom.sh mismatch.  usage: vlocate.py DIR SEED...   (DIR is printed by run_vrandom.sh)
SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1"""
import sys,re,subprocess
d=sys.argv[1]
for s in sys.argv[2:]:
    a=open(f"{d}/{s}.ref").read().split(); b=open(f"{d}/{s}.sig").read().split()
    n=[i for i in range(len(a)) if a[i]!=b[i]]
    if not n: continue
    i=n[0]; m=[j for j in range(len(a)) if a[j].startswith("00000000feed")]
    before=[j for j in m if j-4<=i]; j=before[-1] if before else m[0]
    k=int(a[j][-4:],16); src=open(f"{d}/{s}.S").read().split(" li a0, ")
    w=re.search(r"word (\S+)",src[k+1]).group(1)
    # a trap record precedes the marker record of the instruction that trapped
    nxt=re.search(r"word (\S+)",src[k+2]).group(1) if k+2<len(src) else "0"
    dis=lambda x: subprocess.run(f"echo '.insn 4, {x}' > {d}/w.S; riscv64-unknown-elf-gcc -march=rv64gcv_zvbb_zvbc_zvkned_zvknhb_zvkg_zvksed_zvksh_zvfh -mabi=lp64 -c -o {d}/w.o {d}/w.S; riscv64-unknown-elf-objdump -d {d}/w.o | tail -1 | cut -f3-",shell=True,capture_output=True,text=True).stdout.strip()
    print(f"seed {s}: {len(n)} diffs, k={k} vl={int(a[j-3],16)} vtype={int(a[j-2],16):#x} vcsr={a[j-1][-1]} vstart={int(a[j-4],16)}  {w} {dis(w)}   next: {nxt} {dis(nxt)}")
    for q in n[:3]: print("    offset",q-j-2,"sail",a[q],"core",b[q])
