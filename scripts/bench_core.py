#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""sim/core_tb, already built (scripts/run_verilator.sh core_tb), on every 3D capture at once.

    python scripts/bench_core.py [sams64:2500 ...] [--jobs 8] [--flip]

A line a capture; --flip also runs each turned 180 degrees. scripts/core_prep.py first.
"""
import argparse
import concurrent.futures as cf
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "scripts"))
import bench_3d  # noqa: E402


def run(job):
    (game, f), flip = job
    p = subprocess.run([REPO / "obj_verilator/core_tb/Vtb_core.exe", f"+set={game}", f"+frame={f}",
                        f"+flip={flip}"], cwd=REPO, capture_output=True, text=True)
    return p.returncode, "\n".join(p.stdout.splitlines()[-1 if p.returncode == 0 else -8:])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("captures", nargs="*")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--flip", action="store_true")
    a = ap.parse_args()
    caps = [(c.split(":")[0], int(c.split(":")[1])) for c in a.captures] or bench_3d.captures()
    bad = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for rc, out in ex.map(run, [(c, f) for c in caps for f in ((0, 1) if a.flip else (0,))]):
            print(out, flush=True)
            bad += rc != 0
    print(f"{bad} failed")
    sys.exit(bad != 0)


if __name__ == "__main__":
    main()
