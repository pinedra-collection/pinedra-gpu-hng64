# Notices

This repository is under the GNU General Public License, version 3 or later, as its files say (`LICENSE`). From elsewhere it has:

| File | What | Terms |
|---|---|---|
| `sys/` | MiSTer's framework, from `Template_MiSTer`, unchanged | its own licences, GPL 2 or later for the most part |
| `rtl/memory/sdram/sdram.sv` | Sorgelig's SDRAM controller for MiSTer, extended (`PROVENANCE.md` beside it; `sdram_upstream_reference.sv` is the file it started from) | GPL 3 or later |
| `rtl/pinedra/` | `input_bridge.sv` and `sync_fifo.sv` of Pinedra GPU SPEC VR2, unmodified | LGPL 3 (`COPYING.LESSER` beside them) |
| `rtl/host/arm_host.sv` | the Hornet core's ring reader, changed for this core (`rtl/pinedra/PROVENANCE.md`) | GPL 3 or later |
| `rtl/video/crt_adjust.sv` | CRT Adjust by Umberto Parisi (rmonic79), changed as its header says (`rtl/video/PROVENANCE.md`) | GPL 3 or later |
| `rtl/3d/spinal/hng64/raster/TriangleSetup.scala`, `SpanWalker.scala`, the span rasteriser, and what `rtl/3d/hng64_raster.v` has of them | after [SpinalVoodoo](https://github.com/fayalalebrun/SpinalVoodoo) by fayalalebrun, changed for this board (`rtl/3d/PROVENANCE.md` has what was taken) | **none given.** A licence has been asked of the author; if it is refused, these parts are rewritten |
| `rtl/pll.v`, `rtl/pll.qip`, `rtl/pll/` | the clock block as Intel's tools generate it | Intel's terms in the file headers |

The behaviour is taken from MAME's `hng64` driver and devices; no MAME code is in the core. `scripts/render_model.py`, `render_3d.py` and what follows from them are MAME's video transcribed into Python.
