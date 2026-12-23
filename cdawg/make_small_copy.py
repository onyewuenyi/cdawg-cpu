#!/usr/bin/env python3
# make_small_copy.py - copy the core's RTL with every module and package renamed (core_s, ooo_pkg_s) and the small core's sizes, so
# that one build can hold big and small cores.  Sizes live in a package, and a package has one value per build.
# usage: make_small_copy.py folder file.sv...      (the Makefile does it for TIER=mixed; edit the originals, never the copies)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
import os, re, sys

out, files = sys.argv[1], sys.argv[2:]
src = {f: open(f).read() for f in files}
names = {m for t in src.values() for m in re.findall(r'^(?:module|package)\s+(\w+)', t, re.M)}
pkgs = {m for t in src.values() for m in re.findall(r'^package\s+(\w+)', t, re.M)}
alt = lambda s: '|'.join(sorted(s, key=len, reverse=True))
rules = [
    (re.compile(r'\b(%s)\b' % alt(pkgs)), r'\1_s'),                                      # packages, wherever they are named
    (re.compile(r'^(module\s+)(%s)\b' % alt(names - pkgs), re.M), r'\1\2_s'),            # a module's own header
    (re.compile(r'(?<![\w.$])(%s)(?=\s+(?:#\s*\(|\w+\s*(?:\[[^\]]*\]\s*)?\())' % alt(names - pkgs)), r'\1_s'),   # and where it is used
]
sized = 0
for f, t in src.items():
    for r, by in rules:
        t = r.sub(by, t)
    sized += t.count('`ifdef CDAWG_SMALL')
    t = t.replace('`ifdef CDAWG_SMALL', '`ifndef CDAWG_SMALL')                           # a mixed build does not define it
    p = os.path.join(out, f)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, 'w').write(t)
if sized != 1:
    sys.exit('make_small_copy.py: expected one CDAWG_SMALL switch, in ooo_pkg, and found %d' % sized)
