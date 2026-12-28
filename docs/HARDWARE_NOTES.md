# Hyper NeoGeo 64: the sets and the video

Source: MAME `src/mame/snk/hng64*.cpp`, `hng64.h` at commit 5ae594bafe9, and `mame -listxml` from MAME 0.285. Everything here
is MAME's model unless marked otherwise. The CPUs, the main board's I/O and the sound are the ARM program's.

## Sets

| Set | Game | Board config | ROM total |
|---|---|---|---|
| `hng64` | BIOS (parent) | | 2 MB bios + 0.5 MB comm + iomcu + fpga |
| `roadedge` | Roads Edge / Round Trip RV (rev.B) | drive | 127 MB |
| `sams64` | Samurai Shodown 64 | fight | 183 MB |
| `xrally` | Xtreme Rally / Off Beat Racer! | drive | 131 MB |
| `bbust2` | Beast Busters: Second Nightmare | shoot | 155 MB |
| `sams64_2` | Samurai Shodown 64: Warriors Rage | fight | not listed; same family as `sams64` |
| `fatfurwa` | Fatal Fury: Wild Ambition (rev.A) | fight | 239 MB |
| `buriki` | Buriki One (rev.B) | fight | 215 MB |

All are `MACHINE_IMPERFECT_GRAPHICS | MACHINE_IMPERFECT_SOUND`; save states unsupported.

Per-game ROM regions (`fatfurwa`, the largest): `gameprg` 16 MB, `scrtile` 64 MB, `sprtile`
64 MB, `textures0..3` 4 x 16 MB, `verts` 12 MB, `l7a1045` 16 MB.

## Video

Display from `-listxml`: 512 x 448 visible, 768 x 528 total, 25 MHz pixel clock, 61.65 Hz.

Three generators, mixed:

- Sprites: sprite RAM `0x20000000-0x2000bfff`, regs `0x20010000`. Tiles from `sprtile`.
- Tilemaps: VRAM `0x20100000-0x2017ffff`, regs `0x20190000`. Tiles from `scrtile`.
- 3D: display list written at `0x20300000`, two frame buffers `0x30100000` and `0x30200000`
  (384 KB each), textures from `textures0..3`, vertices from `verts`. MAME:
  `hng64_3d.ipp`, 1541 lines.
- Palette `0x20200000` (16 KB); transition control `0x20208000` (fades/blends).

Flip screen: the board has none that MAME knows of (no flip bit in `hng64_v.cpp`, no DIP switches), so the core's Flip Screen
is its own, from the OSD. It turns the whole picture 180 degrees in `rtl/video/hng64_vtiming.sv`: display line d is rendered
from source line 447 - d and the output line buffer is read from x = 511 down, so no layer changes, and no per-game offsets
arise; the 3D's colour plane is read the same way. Checked by `sim/core_tb +flip=1` against the model's frame turned 180
degrees (`scripts/video_regress.sh`; `docs/HACKS.md` has what a flipped frame leaves out).
