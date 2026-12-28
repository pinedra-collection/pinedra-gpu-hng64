#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The geometry engine alone (sim/geo_tb) on bench_3d.py's captures.

    scripts/run_verilator.sh geo_tb --build
    python scripts/bench_geo.py --record        # debug/<set>-f<frame>/geo_gold.txt from this engine, 60 uploads
    python scripts/bench_geo.py                 # every triangle against geo_gold.txt, and the clocks
"""
import argparse
import concurrent.futures as cf
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bench_3d import REPO, captures  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--record", action="store_true")
    ap.add_argument("--jobs", type=int, default=12)
    ap.add_argument("--plus", action="append", default=[])
    a = ap.parse_args()
    exe = REPO / "obj_verilator" / "geo_tb" / "Vtb_geo.exe"

    def one(c):
        game, f = c
        p = subprocess.run([str(exe), f"+cap=debug/{game}-f{f}", f"+verts=debug/rom/{game}-verts.bin",
                            *(["+record=geo_gold.txt", "+last=60"] if a.record else ["+events=geo_gold.txt"]), *a.plus],
                           cwd=REPO, capture_output=True, text=True)
        return c, p.returncode, (p.stdout + p.stderr).strip().splitlines()
    bad = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for c, rc, out in ex.map(one, captures()):
            bad += rc != 0
            m = re.search(r"(\d+) triangles.*?(\d+) clocks in uploads", out[-1] if out else "")
            old = re.search(r"estimate (\d+)", out[-1] if out else "")
            if rc or not m:
                print(f"{c[0]} {c[1]}: " + "\n  ".join(out[:14]))
            else:
                print(f"{c[0]} {c[1]}: {m[1]} triangles " + ("recorded" if a.record else "equal") +
                      f", {int(m[2]) / 1000:.0f} K clocks" + (f" (recorded {int(old[1]) / 1000:.0f} K)" if old else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
