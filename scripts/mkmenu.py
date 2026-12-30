#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""mkmenu.py [--stp] OUT.mif        the menu text's memory (conf_rom.sv), from rtl/confstr.txt
mkmenu.py --rest OUT.txt          the core's lines a program repeats behind its own (docs/osd_rest.txt)
mkmenu.py --check                 docs/osd_rest.txt is what rtl/confstr.txt makes

rtl/confstr.txt has three kinds of line besides those scripts/mkconfstr.py reads:
    #rel X   X in the release revision, left out of HyperNG64_stp
    #stp X   X in HyperNG64_stp only
    #own X   X in the compiled text, left out of the rest file: the ARM program's own lines, which
             it gives with its others when it has lines (docs/HOST_PORT.md, "The menu")
scripts/pre_flow.tcl runs the first form before a compile, scripts/video_regress.sh the last.
"""
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, '..', 'rtl', 'confstr.txt')
REST = os.path.join(HERE, '..', 'docs', 'osd_rest.txt')
ROOM = 927


def text(stp, own):
    out = []
    for l in open(SRC, encoding='ascii').read().split('\n'):
        m = re.match(r'#(rel|stp|own) (.*)$', l)
        if not m:
            out.append(l)
        elif m.group(1) == 'own':
            if own:
                out.append(m.group(2))
        elif (m.group(1) == 'stp') == stp:
            out.append(m.group(2))
    return '\n'.join(out) + '\n'


def run(t, mif, rest=None):
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, 'confstr.txt')
        open(src, 'w', encoding='ascii', newline='\n').write(t)
        cmd = [sys.executable, os.path.join(HERE, 'mkconfstr.py'), src, mif or os.path.join(d, 'x.mif')]
        if rest:
            cmd += ['--rest', rest]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            sys.exit('mkmenu.py: ' + (r.stderr or r.stdout).strip().replace(src, 'rtl/confstr.txt'))
        return r.stdout.strip()


def rest_text():
    with tempfile.TemporaryDirectory() as d:
        f = os.path.join(d, 'rest.txt')
        run(text(False, False), None, f)
        items = [l for l in open(f, encoding='ascii').read().split('\n') if l and not l.startswith('#')]
    n = sum(len(i) for i in items)
    return ('# The core\'s own OSD lines, which a program with lines of its own gives behind them (pinedra_osd.py --rest;\n'
            '# docs/HOST_PORT.md, "The menu"). Made from rtl/confstr.txt by scripts/mkmenu.py --rest: they belong to the\n'
            '# build of the same commit. %d of the %d characters a program\'s text has, which leaves %d.\n'
            % (n, ROOM, ROOM - n) + '\n'.join(items) + '\n')


def main():
    a = sys.argv[1:]
    if a == ['--check']:
        if open(REST, encoding='ascii').read().replace('\r\n', '\n') != rest_text():
            sys.exit('docs/osd_rest.txt is not what rtl/confstr.txt makes: python scripts/mkmenu.py --rest docs/osd_rest.txt')
        print('docs/osd_rest.txt: as rtl/confstr.txt makes it')
    elif len(a) == 2 and a[0] == '--rest':
        open(a[1], 'w', encoding='ascii', newline='\n').write(rest_text())
    elif a and a[-1].endswith('.mif') and a[:-1] in ([], ['--stp']):
        print(run(text(bool(a[:-1]), True), a[-1]))
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
