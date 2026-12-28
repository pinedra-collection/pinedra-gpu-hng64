#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The 3D events of a capture's write log, for sim/g3d_tb: no model, so a whole run takes seconds.

    python scripts/events_3d.py sams64 play6000      # debug/sams64-play6000/geo_events.txt

"I samsho vlen", then per event "C <frame>" (a clearing vblank, with the frame counter of the log)
or "U" + the display list's 256 words and the wrap table's 32 bytes, in hex: geo_engine.py --dump's
format without the triangles, which only sim/geo_tb reads.
"""
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent


def samsho(game):
    """init_ss64's m_samsho64_3d_hack"""
    return int(game in ("sams64", "sams64_2"))


def events(game, d):
    vlen = (REPO / "debug" / "rom" / f"{game}-verts.bin").stat().st_size // 2
    dl, wrap, tc = [0] * 256, [0] * 32, 0
    n = [0, 0]
    with open(d / "wlog.trace") as f, open(d / "geo_events.txt", "w") as out:
        out.write(f"I {samsho(game)} {vlen}\n")
        for line in f:
            if line[0] == "#":
                if line.startswith("# capture"):
                    break
                if line.startswith("# frame") and (tc >> 16) & 1:
                    out.write(f"C {line.split()[2]}\n")
                    n[0] += 1
                continue
            p = line.split("\t")
            if p[1] != "w":
                continue
            addr = int(p[2], 16)
            if not (0x20300000 <= addr <= 0x20300200 or 0x30000010 <= addr < 0x30000030
                    or addr == 0x20208050):
                continue
            mask, data = int(p[3], 16), int(p[4], 16)
            if addr == 0x20300200:
                out.write("U " + " ".join(f"{w:x}" for w in dl) + " " + " ".join(f"{b:x}" for b in wrap) + "\n")
                n[1] += 1
            elif addr == 0x20208050:
                tc = (tc & ~mask) | (data & mask)
            elif addr < 0x20300200:
                o = (addr - 0x20300000) >> 1
                w = ((dl[o] << 16 | dl[o + 1]) & ~mask) | (data & mask)
                dl[o], dl[o + 1] = w >> 16, w & 0xFFFF
            else:
                for k in range(4):
                    if mask & (0xFF000000 >> (8 * k)):
                        wrap[addr - 0x30000010 + k] = (data >> (24 - 8 * k)) & 0xFF
    return n


if __name__ == "__main__":
    for name in sys.argv[2:]:
        c, u = events(sys.argv[1], REPO / "debug" / f"{sys.argv[1]}-{name}")
        print(f"{sys.argv[1]} {name}: {c} clearing vblanks, {u} uploads")
