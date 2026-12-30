#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""check_pll.py [FILE]     rtl/pll/pll_0002.v's counters make the frequencies and phases it states

A reconfigurable altera_pll is built from the counters; the stated values are only its label, and Quartus does
not compare them. Nor does a bench: none has the PLL in it.
"""
import os
import re
import sys

F = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'rtl', 'pll', 'pll_0002.v')
P = dict(re.findall(r'^\s*\.(\w+)\("?([^")]*)"?\)', open(F, encoding='ascii').read(), re.M))


def count(name, i=''):
    if P[name + '_bypass_en' + i] == 'true':
        return 1
    return int(P[name + '_hi_div' + i]) + int(P[name + '_lo_div' + i])


ref = float(P['reference_clock_frequency'].split()[0])
tick = 1e6 * count('n_cnt') / (ref * count('m_cnt'))          # ps: what the output counters count
bad = []
for i in map(str, range(int(P['number_of_clocks']))):
    mhz = 1e6 / (tick * count('c_cnt', i))
    ps = tick * (int(P['c_cnt_prst' + i]) - 1 + int(P['c_cnt_ph_mux_prst' + i]) / 8)
    says = float(P['output_clock_frequency' + i].split()[0]), float(P['phase_shift' + i].split()[0])
    if abs(mhz - says[0]) > 1e-3 or abs(ps - says[1]) > 1:
        bad.append('output %s: says %g MHz, %g ps; its counters make %g MHz, %g ps' % (i, *says, mhz, ps))
if bad:
    sys.exit('rtl/pll/pll_0002.v:\n  ' + '\n  '.join(bad))
print('rtl/pll/pll_0002.v: its counters make what it states')
