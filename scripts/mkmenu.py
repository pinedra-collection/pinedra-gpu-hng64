#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""mkmenu.py [--stp] OUT.mif        the menu text's memory (conf_rom.sv), from rtl/confstr.txt
mkmenu.py --rest OUT.txt          the core's lines a program repeats behind its own (docs/osd_rest.txt)
mkmenu.py --check                 docs/osd_rest.txt is what rtl/confstr.txt makes, and the option bits' table in
                                  docs/HOST_PORT.md, their master list, agrees with the menu and the RTL

rtl/confstr.txt has three kinds of line besides those scripts/mkconfstr.py reads:
    #rel X   X in the release revision, left out of HyperNG64_stp
    #stp X   X in HyperNG64_stp only
    #own X   X in the compiled text, left out of the rest file: the ARM program's own lines, which
             it gives with its others when it has lines (docs/HOST_PORT.md, "The menu")
scripts/pre_flow.tcl runs the first form before a compile, scripts/video_regress.sh the last.
"""
import glob
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, '..', 'rtl', 'confstr.txt')
REST = os.path.join(HERE, '..', 'docs', 'osd_rest.txt')
PORT = os.path.join(HERE, '..', 'docs', 'HOST_PORT.md')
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


def span(s):
    hi, _, lo = s.partition(':')
    return range(int(lo or hi), int(hi) + 1)


def bits_wrong():
    """What is wrong with HOST_PORT.md's table. Its rows' last cell says who reads the bits: 'core...' is this
    repository's RTL, '' nobody, anything else software. A core option without a line in rtl/confstr.txt says so."""
    bad, row = [], {}
    doc = open(PORT, encoding='utf-8').read()
    for l in doc.split('| Option bits |', 1)[1].split('\n')[2:]:
        if not l.startswith('|'):
            break
        cells = [c.strip() for c in l.strip().strip('|').split('|')]
        for r in cells[0].split(','):
            for b in span(r.strip()):
                if b in row:
                    bad.append('bit %d is in two rows' % b)
                row[b] = (cells[1], cells[2])
    bad += ['bit %d is in no row' % b for b in range(128) if b not in row]
    bad += ['bit %d is not one of the 128' % b for b in row if b > 127]

    menu = set()
    for stp in (False, True):
        for m in re.finditer(r'^[Hh\dP]*[OTRt]\[([\d:]+)\]', text(stp, True), re.M):
            menu |= set(span(m.group(1)))
    # the option word is `status` or `opt`; a slice of more than 8 bits passes the word on
    rtl = {}
    root = os.path.join(HERE, '..')
    own = os.path.join(root, 'rtl', 'pinedra')
    for f in [os.path.join(root, 'HyperNG64.sv')] + glob.glob(os.path.join(root, 'rtl', '**', '*.sv'), recursive=True):
        if f.startswith(own):
            continue
        for m in re.finditer(r'\b(?:status|opt)\s*\[([\d:]+)\]', re.sub(r'//.*', '', open(f, encoding='utf-8').read())):
            if len(span(m.group(1))) <= 8:
                for b in span(m.group(1)):
                    rtl.setdefault(b, os.path.basename(f))
    for b in range(128):
        what, who = row.get(b, ('', ''))
        core = who.startswith('core')
        if b in rtl and not core:
            bad.append('bit %d is read by %s, and its row does not say core' % (b, rtl[b]))
        if core and b not in rtl:
            bad.append("bit %d is the core's by its row, and no RTL reads it" % b)
        if b in menu and not who:
            bad.append('bit %d has a line in rtl/confstr.txt, and its row says nobody reads it' % b)
        if core and b not in menu and "Not in the core's own menu" not in what:
            bad.append('bit %d is an option of the core without a line in rtl/confstr.txt, and its row does not say so' % b)
        if b in menu and "Not in the core's own menu" in what:
            bad.append("bit %d has a line in rtl/confstr.txt, and its row says it is not in the core's own menu" % b)
    return bad


def main():
    a = sys.argv[1:]
    if a == ['--check']:
        if open(REST, encoding='ascii').read().replace('\r\n', '\n') != rest_text():
            sys.exit('docs/osd_rest.txt is not what rtl/confstr.txt makes: python scripts/mkmenu.py --rest docs/osd_rest.txt')
        bad = bits_wrong()
        if bad:
            sys.exit("docs/HOST_PORT.md, the option bits' table:\n  " + '\n  '.join(bad))
        print("docs/osd_rest.txt: as rtl/confstr.txt makes it; docs/HOST_PORT.md's option bits: as the menu and the RTL have them")
    elif len(a) == 2 and a[0] == '--rest':
        open(a[1], 'w', encoding='ascii', newline='\n').write(rest_text())
    elif a and a[-1].endswith('.mif') and a[:-1] in ([], ['--stp']):
        print(run(text(bool(a[:-1]), True), a[-1]))
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
