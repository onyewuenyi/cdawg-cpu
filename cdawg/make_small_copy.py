#!/usr/bin/env python3
# make_small_copy.py - copy the core's RTL with every module and package renamed (core_s, ooo_pkg_s) and the small core's sizes, so
# that one build can hold big and small cores.  Sizes live in a package, and a package has one value per build.  With --mid the
# copy has the mid-size core's sizes and names that end in _m, for a build of three sizes.
# usage: make_small_copy.py [--mid] folder file.sv...      (the Makefile does it for TIER=mixed and three; edit the originals, never the copies)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
import os, re, sys

mid = sys.argv[1] == '--mid'
out, files = sys.argv[2:][0] if mid else sys.argv[1], sys.argv[3:] if mid else sys.argv[2:]
sfx, switch = ('_m', '`ifdef CDAWG_MID') if mid else ('_s', '`ifdef CDAWG_SMALL')
src = {f: open(f).read() for f in files}
names = {m for t in src.values() for m in re.findall(r'^(?:module|package)\s+(\w+)', t, re.M)}
pkgs = {m for t in src.values() for m in re.findall(r'^package\s+(\w+)', t, re.M)}
alt = lambda s: '|'.join(sorted(s, key=len, reverse=True))
rules = [
    (re.compile(r'\b(%s)\b' % alt(pkgs)), r'\1' + sfx),                                    # packages, wherever they are named
    (re.compile(r'^(module\s+)(%s)\b' % alt(names - pkgs), re.M), r'\1\2' + sfx),          # a module's own header
    (re.compile(r'(?<![\w.$])(%s)(?=\s+(?:#\s*\(|\w+\s*(?:\[[^\]]*\]\s*)?\())' % alt(names - pkgs)), r'\1' + sfx),   # and where it is used
]
sized = 0
for f, t in src.items():
    for r, by in rules:
        t = r.sub(by, t)
    sized += t.count(switch)
    t = t.replace(switch, switch.replace('ifdef', 'ifndef'))                             # a build of several sizes does not define it
    p = os.path.join(out, f)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, 'w').write(t)
if sized != 1:
    sys.exit('make_small_copy.py: expected one %s switch, in ooo_pkg, and found %d' % (switch[7:], sized))
