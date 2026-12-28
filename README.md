# The Hyper NeoGeo 64 variant

A MiSTer core (DE10-Nano) that takes the place of the graphics side of SNK's Hyper NeoGeo 64 board, for a port of its games
that runs on the MiSTer's ARM. The program there does what the board's VR4300, its I/O MCU and its sound board did. The FPGA has
the rest:

| Block | What | Folder |
|---|---|---|
| 3D | the display lists' queue, two microcoded geometry engines and a rasteriser with its texture and depth caches, at 100 MHz ([`docs/VIDEO_3D.md`](docs/VIDEO_3D.md)) | `rtl/3d/`, `rtl/hng64_3d.sv` |
| 2D and video | four tilemaps, sprites, the mixer, the palette, the 3D layer's read-out and the video timing, at 125 MHz ([`docs/VIDEO_2D.md`](docs/VIDEO_2D.md)) | `rtl/video/` |
| Memory | DDR3 for the graphics ROM and the 3D's planes, SDRAM for tile VRAM ([`docs/MEMORY.md`](docs/MEMORY.md)) | `rtl/memory/` |
| Link | the reader of the ARM's command ring, and the input ring | `rtl/host/`, `rtl/pinedra/` |

![What runs where](docs/split.svg)

It shares Pinedra GPU's way in, not its rasteriser: the control block, the command ring, fences, the input ring and the OSD's
words, with a tag of its own, "PH64".

- [`INTEGRATION.md`](INTEGRATION.md): what an ARM program does to drive the core, with a picture of one frame.
- [`docs/HOST_PORT.md`](docs/HOST_PORT.md): the port behind the ring reader.
- [`docs/HACKS.md`](docs/HACKS.md): where the core is not what the hardware is. [`docs/MAME_KLUDGES.md`](docs/MAME_KLUDGES.md): MAME's guesses it copies.
- [`docs/PERF.md`](docs/PERF.md): the 3D's speed, and each build's fit and timing.
- [`docs/HARDWARE_NOTES.md`](docs/HARDWARE_NOTES.md): the sets and the video as MAME has them.

The behaviour follows MAME's `hng64` driver. The sets are `roadedge`, `xrally`, `sams64`, `sams64_2`, `fatfurwa`, `buriki` and
`bbust2`. There is no ROM data here, and the core shows nothing without the ARM program, which is not here either.

## Status

- **On the board:** by the ARM side's report, with build `84e5f17` (seed 3), all seven sets start and show their pictures. In 45
  to 60 s of attract the 3D was late at 26 vblanks in `buriki`, 10 to 28 in `bbust2`, 4 in `fatfurwa` and 0 in the other four.
  Not explained yet, and not checked from this repository.
- **Timing:** no build meets the 3D's 100 MHz clock at 100 C yet. The best, `84e5f17` seed 3, misses by 0.021 ns on one path.
  The SDRAM's read data does not close by analysis and works on the board (`docs/HACKS.md`).
- **Fit:** 34,025 of 41,910 ALMs (81%), 481 of 553 M10K, 86 of 112 DSP blocks.
- **Speed, in simulation:** a 3D frame has 1,622 K clocks of 100 MHz. The heaviest of 2,485 frames measured across the seven
  sets takes 1,451 K (`bbust2`); the other sets take 1,301 K at most. DDR3's latency on the board has not been measured.
- **Not there:** an interlaced 15 kHz mode (the picture is 448 lines progressive at 32.55 kHz), a real-time clock, a panel for
  the ARM's overlay.

Commits named in the documents and comments are those of the development history, which is not published; this repository
has squashes of it. Some comments name documents of the full core, which has its CPUs in the FPGA
([Arcade-HyperNG64_MiSTer](https://github.com/ppriest/Arcade-HyperNG64_MiSTer)): its roadmap, workflow and lessons.

## Building

Quartus Prime Lite 17.0.2, revision `HyperNG64`:

```
python scripts/build_staged.py --rev HyperNG64 --seed 3
```

builds the committed tree in a worktree beside the repository and prints every clock's slack; opening `HyperNG64.qpf` works
too. `sys/` is MiSTer's framework from `Template_MiSTer`, unchanged. `HyperNG64_stp` is the same core with its probes.

`rtl/3d/hng64_raster.v` is generated from the SpinalHDL in `rtl/3d/spinal/` by `scripts/gen_3d_rtl.sh`, and committed, so a
build needs no Scala.

## Benches

Verilator, run by `scripts/run_verilator.sh <bench>`; the sources of each are in `sim/<bench>/verilator.files`.

- `host_tb` needs no data: random sessions of ring commands through the reader, against a model of the ARM.
- The others compare the RTL with a software model of MAME's video (`scripts/render_model.py`, `scripts/render_3d_fx.py`),
  pixel for pixel, on frames captured from MAME (`scripts/mame_capture.py`). They need MAME and the ROMs.
  `scripts/video_regress.sh` runs them all, 226 checks; `scripts/bench_3d.py` measures the 3D's clocks a frame.

## Licence

GPL-3.0-or-later, as the files say ([`LICENSE`](LICENSE)). What comes from elsewhere is in [`NOTICE.md`](NOTICE.md).
One part has no licence from its author yet: the triangle setup and span walker follow SpinalVoodoo's.

Written with heavy use of a coding assistant; the commits carry a `Co-Authored-By` trailer.

## Thanks

- **Sorgelig** and the **MiSTer-devel team** for the framework and the SDRAM controller.
- The **MAMEdev team**: David Haywood, Angelo Salese, ElSemi and Andrew Gardner for `hng64`.
- **fayalalebrun** for [SpinalVoodoo](https://github.com/fayalalebrun/SpinalVoodoo).
- **rmonic79** for CRT Adjust.
- The **Pinedra** authors for the interface and the input bridge.
