#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""What sim/core_tb compares the core's displayed frame with, from a capture the 3D model has drawn.

    python scripts/core_prep.py sams64:2500 ...     # after bench_3d.py --prep
    python scripts/core_prep.py                     # every 3D capture

debug/<set>-f<N>/core_want.bin: "x0 y0 w h" as four little-endian u32, then the window's RGB bytes: the
2D model over the capture's memories, the 3D buffer (raster_color.bin) blended in. Where the game
changed video registers with the picture on screen, the lines above keep the old ones, as MAME draws
them, but the 3D buffer is the finished one throughout: the core shows whole 3D frames. Then the window
again with the last registers for every line, for the flipped run, which makes no such change.
debug/<set>-f<N>/core_splits.txt: a line per such change, the scan line and the 14 registers before it.
"""
import concurrent.futures as cf
import struct
import sys
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "scripts"))
import bench_3d  # noqa: E402
import render_3d as r3  # noqa: E402
import render_model as rm  # noqa: E402
import rom_regions  # noqa: E402


def splits(d):
    regs = [0] + [0xDEADBEEF] * 13
    out = []
    with open(d / "wlog.trace") as f:
        for line in f:
            if line[0] == "#":
                if line.startswith("# capture"):
                    break
                if line.startswith("# frame"):
                    out = []
                continue
            p = line.rstrip("\n").split("\t")
            if p[1] != "w" or not p[2].upper().startswith("201900"):
                continue
            i = (int(p[2], 16) - 0x20190000) >> 2
            if i >= 14:
                continue
            mask, v = int(p[3], 16), int(p[5]) if len(p) > 5 else 0
            new = (regs[i] & ~mask) | (int(p[4], 16) & mask)
            if new != regs[i] and 0 < v < 448 and not (out and out[-1][0] == v):
                out.append((v, list(regs)))
            regs[i] = new
    return out


def prep(c):
    game, n = c
    d = REPO / "debug" / f"{game}-f{n}"
    cap = rm.Capture(d)
    gfx = rm.Gfx(rm.reorder_scrtile(rom_regions.region(game, "scrtile")))
    spr = rm.Gfx(rom_regions.region(game, "sprtile"))
    color = np.fromfile(d / "raster_color.bin", dtype="<u2")
    min_y, vis_h = r3.visible_area(cap)
    fb = cap._fbctrl
    sp = splits(d)
    st = dict(fbcontrol=list(fb[:4]), fbscroll=struct.unpack(">I", fb[8:12])[0], roadedge=game == "roadedge",
              vregs=[int(x) for x in cap.videoregs[:14]], vis=(min_y, vis_h),
              splits=[(v, r, color) for v, r in sp])
    imgs = [r3.render_in_parts(rm, cap, gfx, spr, color, s)[min_y:min_y + vis_h, :512].astype(np.uint8)
            for s in (st, dict(st, splits=[]))]
    x0, w = int(cap.tcram[1]) >> 16, int(cap.tcram[2]) >> 16
    with open(d / "core_want.bin", "wb") as f:
        f.write(struct.pack("<4I", x0, min_y, 512, vis_h) + imgs[0].tobytes() + imgs[1].tobytes())
    with open(d / "core_splits.txt", "w") as f:
        for v, r in sp:
            f.write(f"{v} " + " ".join(f"{x:x}" for x in r) + "\n")
    return f"{game} {n}: window {x0},{min_y} {w}x{vis_h}, changes at lines {[v for v, _ in sp]}"


def main():
    caps = [(a.split(":")[0], int(a.split(":")[1])) for a in sys.argv[1:]] or bench_3d.captures()
    with cf.ProcessPoolExecutor(6) as ex:
        for s in ex.map(prep, caps):
            print(s)


if __name__ == "__main__":
    main()
