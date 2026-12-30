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
| Framework | Pinedra's, in the place of MiSTer's `sys/`: the link to MiSTer's main program, the OSD, HDMI's scaler, the analog outputs, the ARM's sound ([`rtl/pinedra/PROVENANCE.md`](rtl/pinedra/PROVENANCE.md)) | `rtl/pinedra/own/` |

![What runs where](docs/split.svg)

It shares Pinedra GPU's way in and its framework, not its rasteriser: the control block, the command ring, fences, the input
ring and the OSD's words, with a tag of its own, "PH64". In MiSTer's menu it is "Pinedra HyperNG64".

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
  Not explained yet. With `3440bae` (seed 4), in 48 s of attract at 15 kHz, `roadedge`'s canyon left out 10,128 lines, `buriki`
  and `fatfurwa` none (`docs/VIDEO_2D.md`, "Tile words from a cache"). With `8183158` (seed 4), which has the canyon's fix, in
  48 s of attract no line was left out: `roadedge` began 3 lines late at 15 kHz and 4 at 31 kHz, `buriki` (15 kHz) and
  `fatfurwa` (both) none, with no vblank where the 3D was late; the other four sets were not run on it. Bob has not been
  looked at on a screen. With `c8d05a1` (seed 5) no line was left out in any of the seven sets, `roadedge` began 3 late, and
  the 3D was late at no vblank. Builds with Pinedra's framework (`3d68342` on) have not been run on a board. None of it was
  checked from this repository.
- **Timing:** `11061e2` seed 1 meets every clock at 100 C but the SDRAM's read data: the 3D's 100 MHz by 0.422 ns, the HDMI
  clock by 0.002 (`docs/PERF.md`, "With Pinedra's framework"). The SDRAM's read data does not close by
  analysis and works on the board (`docs/HACKS.md`).
- **Fit:** 33,161 of 41,910 ALMs (79%), 529 of 553 M10K, 84 of 112 DSP blocks.
- **Speed, in simulation:** a 3D frame has 1,622 K clocks of 100 MHz. The heaviest of 2,485 frames measured across the seven
  sets takes 1,451 K (`bbust2`); the other sets take 1,301 K at most. DDR3's latency on the board has not been measured.
- **Video:** on the analog output 15 kHz interlaced by default, a field of 224 lines for each game frame, or 448 lines at
  31 kHz from the OSD; at 15 kHz also 224 progressive lines. The picture's position and a flicker filter are on Pinedra's
  Video page; this core does not have CRT Adjust. In simulation the two fields together equal the progressive frame; not seen on a monitor yet. HDMI
  shows all 448 lines of every frame, which the core writes to DDR3 for Pinedra's scaler.
- **Not there:** a real-time clock; CRT Adjust; integer scaling on HDMI, 50 Hz and VSync from HDMI (`docs/HOST_PORT.md`,
  "Pinedra's features").

Commits named in the documents and comments are those of the development history, which is not published; this repository
has squashes of it. Some comments name documents of the full core, which has its CPUs in the FPGA
([Arcade-HyperNG64_MiSTer](https://github.com/ppriest/Arcade-HyperNG64_MiSTer)): its roadmap, workflow and lessons.

## Building

Quartus Prime Lite 17.0.2, revision `HyperNG64`:

```
python scripts/build_staged.py --rev HyperNG64 --seed 3
```

builds the committed tree in a worktree beside the repository and prints every clock's slack; opening `HyperNG64.qpf` works
too. Before a compile `scripts/pre_flow.tcl` makes the menu text's memory, the colour encoder's table and a copy of one of
Intel's PLL reconfiguration files from the Quartus installation, so `python` has to be on the path. `HyperNG64_stp` is the
same core with its probes and the Debug page. `sys/` is MiSTer's framework, which the core was built on before Pinedra's;
it is not compiled.

`rtl/3d/hng64_raster.v` is generated from the SpinalHDL in `rtl/3d/spinal/` by `scripts/gen_3d_rtl.sh`, and committed, so a
build needs no Scala.

## Benches

Verilator, run by `scripts/run_verilator.sh <bench>`; the sources of each are in `sim/<bench>/verilator.files`.

- `host_tb` needs no data: random sessions of ring commands through the reader, against a model of the ARM.
- The others compare the RTL with a software model of MAME's video (`scripts/render_model.py`, `scripts/render_3d_fx.py`),
  pixel for pixel, on frames captured from MAME (`scripts/mame_capture.py`). They need MAME and the ROMs.
  `scripts/video_regress.sh` runs them all, 315 checks; `scripts/bench_3d.py` measures the 3D's clocks a frame.

## Licence

GPL-3.0-or-later, as the files say ([`LICENSE`](LICENSE)). What comes from elsewhere is in [`NOTICE.md`](NOTICE.md).
The triangle setup, span walker and span rasteriser come from SpinalVoodoo and are under CERN-OHL-W-2.0, as it is.

Written with heavy use of a coding assistant; the commits carry a `Co-Authored-By` trailer.

## Thanks

- **Sorgelig** and the **MiSTer-devel team** for MiSTer and the SDRAM controller.
- The **MAMEdev team**: David Haywood, Angelo Salese, ElSemi and Andrew Gardner for `hng64`.
- **fayalalebrun** for [SpinalVoodoo](https://github.com/fayalalebrun/SpinalVoodoo).
- The **Pinedra** authors for the interface, the framework and the input bridge.
