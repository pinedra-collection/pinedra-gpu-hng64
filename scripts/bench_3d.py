#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""sim/g3d_tb on every 3D capture at once: the picture against the model, a frame's clk3d clocks and
where they go.

    python scripts/bench_3d.py                       # every debug/<set>-f<N> with a wlog.trace
    python scripts/bench_3d.py sams64:2500 ...       # these
        --prep        first render each with the model (render_3d_fx.py --dump) and extract its events
        --jobs N      at once (default 8)
        --lat N --busy N    the DDRAM model (60, 20)
        --tag T       a copy of the bench's binary, so another build of it can run meanwhile
        --save FILE   the table as JSON; --against FILE adds the change from it

A frame is what +prof prints last: from the frame before being offered to this one being offered, with
every upload waiting in the queue, so the clocks are the 3D's own. `vbl` is how many video frames the
game gives it (the clearing vblanks' distance), and the budget is 1,622 K clocks at 100 MHz for each.
"""
import argparse
import concurrent.futures as cf
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "scripts"))
import events_3d  # noqa: E402

FRAME_K = 1622.0
OBJ = REPO / "obj_verilator" / "g3d_tb"


def stale(exe):
    """The bench's sources newer than its binary."""
    src = [REPO / x for x in (REPO / "sim/g3d_tb/verilator.files").read_text().split() if x[0] not in "+-/#"]
    src += [REPO / "sim/g3d_tb/main.cpp", *(REPO / "rtl/3d").glob("*.hex")]
    t = exe.stat().st_mtime
    return [x.name for x in src if x.exists() and x.stat().st_mtime > t]


def captures():
    out = []
    for d in sorted((REPO / "debug").glob("*-f[0-9]*")):
        m = re.fullmatch(r"(\w+)-f(\d+)", d.name)
        if m and (d / "wlog.trace").exists():
            out.append((m[1], int(m[2])))
    return out


def prep(c):
    game, f = c
    p = subprocess.run([sys.executable, "scripts/render_3d_fx.py", game, str(f), "--dump"], cwd=REPO,
                       capture_output=True, text=True)
    if p.returncode:
        return c, "MODEL FAILED: " + p.stderr[-400:]
    events_3d.events(game, REPO / "debug" / f"{game}-f{f}")
    return c, [x for x in p.stdout.splitlines() if x.startswith("frame")][-1]


def vblanks(d):
    c = [int(x.split()[1]) for x in open(d / "geo_events.txt") if x[0] == "C" and len(x.split()) > 1]
    return c[-1] - c[-2] if len(c) > 1 else 1


def run(c, exe, lat, busy, extra):
    game, f = c
    d = f"debug/{game}-f{f}"
    p = subprocess.run([str(exe), f"+cap={d}", f"+tex=debug/rom/{game}-textures0.bin",
                        f"+verts=debug/rom/{game}-verts.bin", f"+lat={lat}", f"+busy={busy}", "+prof", *extra],
                       cwd=REPO, capture_output=True, text=True)
    out = p.stdout
    (REPO / d / "g3d.log").write_text(out + p.stderr, encoding="utf-8")
    r = {"ok": p.returncode == 0 and "PASS" in out}
    m = re.search(r"(\d+) of 262144 pixels", out)
    r["bad"] = int(m[1]) if m else -1
    prof = re.findall(r"prof: (\d+) clk3d: geo busy (\d+) \(out blocked (\d+)\), raster busy (\d+) \(geo idle (\d+)\)"
                      r".*?; (\d+) uploads, (\d+) triangles", out)
    if prof:
        r.update(zip(("clk", "geo", "blocked", "raster", "ronly", "ups", "tris"), map(int, prof[-1])))
    fb = re.findall(r"front busy (\d+) \(link full (\d+)\), back busy (\d+)", out)
    if fb:
        r.update(zip(("front", "linkfull", "back"), map(int, fb[-1])))
    r["vbl"] = vblanks(REPO / d)
    return c, r


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("caps", nargs="*")
    ap.add_argument("--prep", action="store_true")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--lat", type=int, default=60)
    ap.add_argument("--busy", type=int, default=20)
    ap.add_argument("--tag", default="")
    ap.add_argument("--variant", default="", help="a build with parameters: run_verilator.sh -GLIMIT=112 is _GLIMIT_112")
    ap.add_argument("--save")
    ap.add_argument("--against")
    ap.add_argument("--plus", action="append", default=[], help="another plusarg for the bench")
    a = ap.parse_args()
    caps = [(x.split(":")[0], int(x.split(":")[1])) for x in a.caps] or captures()
    if a.prep:
        with cf.ThreadPoolExecutor(a.jobs) as ex:
            for c, msg in ex.map(prep, caps):
                print(f"{c[0]} {c[1]}: {msg}", flush=True)
    exe = OBJ.with_name(OBJ.name + a.variant) / "Vtb_g3d.exe"
    if stale(exe):
        sys.exit(f"{exe.name} is older than {', '.join(stale(exe))}: scripts/run_verilator.sh g3d_tb --build")
    if a.tag:
        shutil.copy2(exe, OBJ / f"Vtb_g3d_{a.tag}.exe")
        exe = OBJ / f"Vtb_g3d_{a.tag}.exe"
    old = json.loads(Path(a.against).read_text()) if a.against else {}
    res = {}
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for c, r in ex.map(lambda c: run(c, exe, a.lat, a.busy, a.plus), caps):
            res[f"{c[0]}:{c[1]}"] = r
    print(f"| {'capture':14s} | pixels | {'clk3d K':>8s} | vbl | budget | {'front K':>7s} | {'back K':>6s} | {'raster K':>8s} "
          f"| triangles |" + (" change |" if old else ""))
    print("|---|---|---|---|---|---|---|---|---|" + ("---|" if old else ""))
    for k, r in res.items():
        if "clk" not in r:
            print(f"| {k} | FAILED, see g3d.log |")
            continue
        chg = ""
        if old:
            o = old.get(k, {}).get("clk")
            chg = f" {100 * (r['clk'] / o - 1):+.1f}% |" if o else " new |"
        print(f"| {k:14s} | {'equal' if r['ok'] else str(r['bad']) + ' DIFFER'} | {r['clk'] / 1000:8.0f} | {r['vbl']} "
              f"| {100 * r['clk'] / 1000 / FRAME_K / r['vbl']:.0f}% | {r.get('front', 0) / 1000:.0f} | {r.get('back', 0) / 1000:.0f} | {r['raster'] / 1000:.0f} "
              f"| {r['tris']} |{chg}")
    if a.save:
        Path(a.save).write_text(json.dumps(res, indent=1))
    return 0 if all(r["ok"] for r in res.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
