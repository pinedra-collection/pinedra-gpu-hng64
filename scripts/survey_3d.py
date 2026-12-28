#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The heavy 3D frames of a long run, measured: every Nth frame through sim/g3d_tb.

    python scripts/survey_3d.py play6000 --every 40 [--sets sams64 ...] [--from 600] [--jobs 10]

Needs debug/<set>-<name>/geo_events.txt (scripts/events_3d.py). Writes survey_3d.csv there: frame,
vblanks, uploads, triangles, clk3d clocks, the engine's and the rasteriser's; prints each set's
heaviest by clocks a video frame.
"""
import argparse
import concurrent.futures as cf
import re
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
EXE = REPO / "obj_verilator" / "g3d_tb" / "Vtb_g3d.exe"
SETS = ["sams64", "sams64_2", "fatfurwa", "buriki", "roadedge", "xrally", "bbust2"]


def part(job):
    game, name, lo, hi, every = job
    p = subprocess.run([str(EXE), f"+cap=debug/{game}-{name}", f"+tex=debug/rom/{game}-textures0.bin",
                        f"+verts=debug/rom/{game}-verts.bin", "+prof", f"+sample={every}", f"+from={lo}",
                        f"+to={hi}"], cwd=REPO, capture_output=True, text=True)
    fr = [tuple(map(int, m)) for m in re.findall(r"survey: frame (\d+), (\d+) uploads, (\d+) vblanks", p.stdout)]
    pr = re.findall(r"prof: (\d+) clk3d: geo busy (\d+) .*?raster busy (\d+) .*?, (\d+) triangles", p.stdout)
    # the first offer closes the empty frame before the first sampled one
    pr = [tuple(map(int, m)) for m in pr][-len(fr):] if fr else []
    if len(pr) != len(fr):
        print(f"{game} {lo}: {len(fr)} frames, {len(pr)} profiles: {p.stdout[-200:]}")
        return game, []
    return game, [(f, v, u, q[3], q[0], q[1], q[2]) for (f, u, v), q in zip(fr, pr)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--sets", nargs="*", default=SETS)
    ap.add_argument("--every", type=int, default=40)
    ap.add_argument("--from", dest="lo", type=int, default=600)
    ap.add_argument("--to", type=int, default=6000)
    ap.add_argument("--jobs", type=int, default=10)
    ap.add_argument("--parts", type=int, default=4)
    a = ap.parse_args()
    step = (a.to - a.lo) // a.parts
    jobs = [(g, a.name, a.lo + k * step, a.lo + (k + 1) * step, a.every) for k in range(a.parts) for g in a.sets]
    rows = {g: [] for g in a.sets}
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for g, r in ex.map(part, jobs):
            rows[g] += r
    for g in a.sets:
        rows[g].sort()
        with open(REPO / "debug" / f"{g}-{a.name}" / "survey_3d.csv", "w") as f:
            f.write("frame,vblanks,uploads,triangles,clk3d,geo,raster\n")
            for r in rows[g]:
                f.write(",".join(map(str, r)) + "\n")
        top = sorted(rows[g], key=lambda r: -r[4] / r[1])[:6]
        over = sum(r[4] / r[1] > 1460e3 for r in rows[g])
        print(f"{g}: {len(rows[g])} frames, {over} over 1,460 K a video frame; heaviest "
              + "; ".join(f"f{r[0]} {r[4] // 1000}K/{r[1]}v geo {r[5] // 1000} ras {r[6] // 1000}" for r in top),
              flush=True)


if __name__ == "__main__":
    main()
