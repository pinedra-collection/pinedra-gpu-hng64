# Hacks, approximations and workarounds in this core

Everything in this core's own RTL or scripts that is known not to be what the
hardware does: a stand-in, a shortcut, a value chosen to make something work, a workaround for a
tool. Each entry is added in the commit that introduces the hack and removed in the commit that
removes it.

This is not `MAME_KLUDGES.md`. That file lists MAME's own guesses that the core reproduces on
purpose because MAME is the reference. This file lists what is ours.

Rules:

- An entry cites `file:line` (or a module and signal name if the line moves often), and the
  evidence column says what was measured, or "unverified".
- "What would make it correct" names the work, not "fix later".
- A hack whose entry is missing is a bug. A hack whose entry is stale is worse: update it in the
  same commit as the code.
- Severity is what a player or a verifier would see: **visible** (wrong pixels, wrong sound, wrong
  timing a game can hit), **latent** (wrong only for input no in-scope set produces), **tooling**
  (affects the build or the bench, not the bitstream).

| What | Where | Why it is a hack | What would make it correct | Evidence | Severity |
|---|---|---|---|---|---|
| 3D on its own 100 MHz clock | `rtl/hng64_3d.sv`, `clk3d`; `rtl/hng64_3d_bridge.sv`; the main PLL's spare output (`rtl/pll/pll_0002.v`) | a timing choice (user decision): the engine, rasteriser and sequence run on a clock not related to the rest, through a Gray-coded queue, synchronisers and one ordered DDR3 command FIFO | none needed if the frame budget holds; a faster clk3d if a set overruns it | g3d_tb and core_tb exact; on hardware buriki renders textured (debug/hw/buriki_full_sheet.png) with polygons missing, in a build where clk3d missed by 1.35 ns | visible if a set's 3D overruns its frame |
| 3D shown one frame behind MAME | `rtl/hng64_3d.sv`, `R_FIN`/`R_SWAP`; `rtl/video/hng64_fb3d.sv`, `shown_*` | MAME draws into the buffer it shows; here a frame draws into one of two colour planes and is shown from the vblank after its clearing vblank, and a frame not finished by then stays off screen a frame longer (user decision, two buffers) | none planned: rendering into the displayed plane would tear | none: unbuilt | visible (3D a frame late against the 2D) |
| A polygon chunk of unknown type is skipped | `scripts/geo_ucode.py`, the chunk dispatch in `poly` | MAME (`recoverPolygonBlock`) consumes its three header words and then transforms and draws whatever its reused polygon slot last held; the engine consumes the same three words and draws nothing | none needed unless a set uses such a chunk: then MAME's behaviour, which is stale data, would have to be modelled | the six captures use types 0x04, 0x05, 0x0F, 0x87, 0x97, 0xC7, 0xD7 only (`geom_int.py` stats) | latent |
| Video renders two lines ahead | `rtl/video/hng64_vtiming.sv`, the pass schedule | a pass of `hng64_video` renders line L while its mixer emits L-1 at its own pace, so the display side buffers that output and starts the pass for line d+2 as line d begins; a mid-screen write to tile VRAM or the palette takes effect with the line being rendered, not the one the beam is on; the video registers are taken per line, and the ARM's `LINE` commands put their changes on the line MAME has them (`docs/HOST_PORT.md`) | a mixer that streams at the pixel clock, which would take one line off; what the board does is unmeasured | `sim/core_tb` exact on 21 captures, two of them (fatfurwa f1320, f2500) with registers changed mid-screen | latent |
| Display sync positions, and progressive output | `rtl/video/hng64_vtiming.sv`, `HS_*`/`VS_*` | MAME gives the totals and blanking (768 x 528, 512 x 448 visible, 25 MHz) but no sync, so hsync is pixels 608-671 (centred in the blanking, which gives CRT Adjust 96 pixels of front porch to work in) and vsync lines 452-455 by choice; and the board draws 264 lines a field interlaced at 15 kHz, which this outputs as MAME runs it, 528 progressive lines at 32.55 kHz | a board's sync measured; an interlaced 15 kHz mode for CRT users | none: chosen | visible (CRT) |
| Flip Screen renders the frame bottom line first | `rtl/video/hng64_vtiming.sv`, `flip_f` | flipped, source line 447 is rendered as the beam starts and line 0 last, so a write the game makes mid-frame lands in the picture where the flipped beam is, not where it would on a board whose monitor were turned | a frame buffer, which would render in source order and read flipped a frame later | `sim/core_tb +flip=1` exact on 21 captures, without their mid-screen changes | latent |
| SDRAM at CL2 and a 2-clock tRCD at 125 MHz, unprovable | `rtl/pll/pll_0002.v` `outclk_3` (180 degrees); `rtl/memory/sdram/sdram.sv` `CAS_LATENCY`, `RASCAS_DELAY`, `dq_in`; `HyperNG64.sdc` | Reads: with the chip numbers in `HyperNG64.sdc` (tAC 6.0, tOH 2.7; part not recorded), the round trip through the FPGA's clock output and input buffer is 6.7 ns at the slow corner and 3.7 at the fast, and the capture edge 12 ns after the chip's misses setup at the slow corners and holds by 0.54 at the fast: no capture phase passes all four (the best, about 1.25 ns later, leaves -0.71 at both). Neither CL2 at 8 ns nor 16 ns from ACTIVE to READ is what MiSTer's memtest runs (CL3 and 3 clocks, a module accepted at 130 MHz or more; a vendor's "validated at 140-150 MHz" is that test), so a module's pass does not cover them. Works on the board. CL3 with a 3-clock tRCD was tried and not kept (user decision): `sys_tb`'s replay 82,486,922 -> 95,285,012 clk2x (+15.5%), its busiest line pass 3,083 -> 3,323 of 3,840 clocks. Built with CL3's typical tAC of 5.4 ns (`cd589b4`, reverted in `7e711ff`), it does not close either: setup -1.267 (slow 100 C) against hold +0.454 (fast -40 C), 0.81 ns short of any capture phase where CL2 is 1.41 short; closing needs tAC 4.59 ns or less with tOH 2.7 | the fitted part's datasheet (CL2 at 8 ns, tRCD); a capture phase measured on the board (the PLL's dynamic phase shift under a memory test) | `20b5e7d` seed 2 netlist with `3023dda`'s SDC: read setup -1.953 / -1.587 (slow 100 / -40 C), +0.694 / +1.085 (fast); hold +2.592 / +2.398, +0.951 / +0.542. `sys_tb` both ways: 0 pixels differ, 0 late passes. Memtest: MiSTer-devel/Memtest_MiSTer `rtl/sdram.v` | latent: wrong data on a module or at a temperature outside this board's margin |

<!-- Examples of the shape, from sibling cores:
| Sound mailbox is a stub that answers the power-on test | `rtl/gx_snd_stub.sv` | No sound CPU yet; the stub returns the reply the test expects and a heartbeat | Phase 3: the real sound board | The game's RAM check passes with it; nothing else is exercised | visible |
| Sound-command spin of 800 CPU clocks after a latch write | `rtl/cpu/…_bus.sv:NNN` | Copies MAME's 40 us wait; the real board's mechanism is unknown | A measurement of the latch on hardware | Without it the second byte overwrote the first (commit) | latent |
| Sound CPU reset held 1,024 clocks | `rtl/….sv:NNN` | MAME's pulse is zero-length; the T80 needs to see it | The measured reset length | A PCB measurement says about one second | latent |
| Screen timing from one game used for every game | `rtl/video/…crtc.sv` | MAME declares 60 Hz with no comment; the one PCB-verified rate is used for all | Per-game timing from PCB measurement | 0.043% from the verified rate | visible |
-->

## Removed

Entries move here when the hack is gone, with the commit that removed it, so a later reader can
tell "never had it" from "had it and fixed it". Delete a row once nothing else refers to it.

| What | Removed by | Replaced with |
|---|---|---|
