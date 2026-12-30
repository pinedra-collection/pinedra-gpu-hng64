# Notices

This repository is under the GNU General Public License, version 3 or later, as its files say (`LICENSE`). From elsewhere it has:

| File | What | Terms |
|---|---|---|
| `rtl/pinedra/own/` (but `ip/`), `scripts/mkconfstr.py`, `scripts/mk_yc_sin.py` | Pinedra GPU's framework for the DE10-Nano, three files changed (`rtl/pinedra/PROVENANCE.md`) | GPL 3. The names "Pinedra" and "Pinedra Collection" have their own terms (`assets/branding/BRAND.md` in Pinedra GPU) |
| `rtl/pinedra/own/ip/` | the framework's PLLs, clock multiplexer, PLL reconfiguration and HPS interface blocks as Intel's Platform Designer generates them, and Pinedra's scripts and lists for them (`README.md` there) | the generated files: Intel's terms in their headers, for programming Intel's devices. The rest: GPL 3 |
| `sys/` | MiSTer's framework, from `Template_MiSTer`, unchanged. Not compiled since the core moved to Pinedra's | its own licences, GPL 2 or later for the most part |
| `rtl/memory/sdram/sdram.sv` | Sorgelig's SDRAM controller for MiSTer, extended (`PROVENANCE.md` beside it; `sdram_upstream_reference.sv` is the file it started from) | GPL 3 or later |
| `rtl/pinedra/` | `input_bridge.sv` and `sync_fifo.sv` of Pinedra GPU SPEC VR2, unmodified | LGPL 3 (`COPYING.LESSER` beside them) |
| `rtl/host/arm_host.sv` | the Hornet core's ring reader, changed for this core (`rtl/pinedra/PROVENANCE.md`) | GPL 3 or later |
| `rtl/3d/spinal/hng64/raster/TriangleSetup.scala`, `SpanWalker.scala`, `Raster.scala`, and the modules of `rtl/3d/hng64_raster.v` made from them | from [SpinalVoodoo](https://github.com/fayalalebrun/SpinalVoodoo) by fayalalebrun, changed for this board (`rtl/3d/PROVENANCE.md` has what was taken and changed) | CERN-OHL-W-2.0 (`rtl/3d/LICENSE.CERN-OHL-W-2.0`), our changes too |
| `rtl/pll.v`, `rtl/pll.qip`, `rtl/pll/` | the clock block as Intel's tools generate it | Intel's terms in the file headers |

Two source files of Intel's PLL reconfiguration block are not here: `rtl/pinedra/own/ip/intel.qip` takes one from the Quartus
installation, and `scripts/pre_flow.tcl` makes the build's changed copy of the other from there (`pll_core_one.v`, not
committed).

The behaviour is taken from MAME's `hng64` driver and devices; no MAME code is in the core. `scripts/render_model.py`, `render_3d.py` and what follows from them are MAME's video transcribed into Python.
