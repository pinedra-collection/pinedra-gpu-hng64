#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The interlaced output beside the progressive frame, from sim/core_tb's files in a capture's folder:
the even field | the odd field | the two put together | the progressive frame | where the last two differ.

    scripts/run_verilator.sh core_tb +set=sams64 +frame=2500
    scripts/run_verilator.sh core_tb +set=sams64 +frame=2500 +ilace=1
    python scripts/field_sheet.py sams64 2500 --out debug/fields.png
"""
import argparse
import struct
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

REPO = Path(__file__).resolve().parent.parent


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("game")
    ap.add_argument("frame", type=int)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    d = REPO / "debug" / f"{a.game}-f{a.frame}"
    x0, y0, w, h = struct.unpack("<4I", (d / "core_want.bin").read_bytes()[:16])

    def img(name, rows):
        return np.frombuffer((d / name).read_bytes(), np.uint8).reshape(rows, w, 3)

    f0, f1 = img("rtl_core_il_f0.bin", (h + 1 - (y0 & 1)) // 2), img("rtl_core_il_f1.bin", (h + (y0 & 1)) // 2)
    both, prog = img("rtl_core_il.bin", h), img("rtl_core.bin", h)
    bad = (both != prog).any(axis=-1)
    diff = np.zeros_like(prog)
    diff[bad] = (255, 0, 0)
    # a field at its own height, its lines twice as far apart as the frame's
    def field(f, odd):
        out = np.zeros_like(prog)
        rows = out[(y0 + odd) & 1 :: 2]
        rows[: len(f)] = f[: len(rows)]
        return out
    panels = [(f"even field, {len(f0)} lines", field(f0, 0)), (f"odd field, {len(f1)} lines", field(f1, 1)), ("the two together", both),
              ("progressive", prog), (f"differ: {int(bad.sum())} pixels", diff)]
    sheet = Image.new("RGB", (len(panels) * (w + 4), h + 18), (32, 32, 32))
    draw = ImageDraw.Draw(sheet)
    for i, (name, p) in enumerate(panels):
        sheet.paste(Image.fromarray(p), (i * (w + 4), 18))
        draw.text((i * (w + 4) + 4, 3), name, fill=(255, 255, 255))
    sheet.save(a.out)
    print(f"{a.out}: {a.game} f{a.frame}, window {w} x {h} at ({x0}, {y0}), {int(bad.sum())} pixels differ")


if __name__ == "__main__":
    main()
