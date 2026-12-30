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
| Display sync positions; the 15 kHz picture | `rtl/video/hng64_vtiming.sv`, `HS_*`/`VS_*`, INTERLACED | MAME gives the totals and blanking (768 x 528, 512 x 448 visible, 25 MHz) but no sync, and runs the board's 264 interlaced lines a field as 528 progressive ones. All positions are by choice. 31 kHz (the OSD's Analog video): MAME's raster, hsync pixels 608-671 (centred in the blanking), vsync lines 452-455. 15 kHz, the default: every frame is still rendered whole and goes out as one field, its even or its odd lines, 264 lines of 768 pixels at 12.5 MHz (16.28 kHz, 61.65 Hz); hsync at the same pixels, vsync three lines long, beginning with an hsync before an even field and half a line before that place before an odd one (Pinedra's `FRAMEWORK_INTERFACE.md`, section 30), so the vsyncs are 264.5 and 263.5 lines apart in turn. The OSD's position moves both syncs. "Progressive" shows the even lines of every frame; the odd ones are not seen. HDMI is not this picture: it has all 448 lines of every frame from DDR3 (`hng64_fbout`) | a board's sync measured, and whether its fields alternate as these do | `sim/core_tb +ilace=1`: the two fields put together equal the model's frame on the 21 captures, and the syncs are as said. Not seen on a monitor or a board | visible (CRT) |
| Flip Screen renders the frame bottom line first | `rtl/video/hng64_vtiming.sv`, `flip_f` | flipped, source line 447 is rendered as the beam starts and line 0 last, so a write the game makes mid-frame lands in the picture where the flipped beam is, not where it would on a board whose monitor were turned | a frame buffer, which would render in source order and read flipped a frame later | `sim/core_tb +flip=1` exact on 21 captures, without their mid-screen changes | latent |
| Interface level 22 without level 18's refresh words | `rtl/host/arm_host.sv`, `SHARED` | 0xC0 says level 22, for a program's own OSD lines; level 18's 0x70 and 0x78 (a program's refresh) are not acted on, because the game's speed is the raster's | a level, or a bit a feature, that can say so | by reading | latent: a Pinedra program that sets a refresh gets none |
| A line of HDMI's picture is left out when DDR3 is behind | `rtl/video/hng64_fbout.sv`, `n_drop` | the writer has two line stores; a line that arrives while both wait for DDR3 is not stored, and that frame's buffer keeps an older frame's line there. 0x40 [47:32] counts them | a third store if a board shows any | `sim/core_tb` checks `fb_drop == 0` in every core case of the regression (DDR3 latency 60, a clock a word written). On the board, by the ARM side's report, 0 in all seven sets with `11061e2` | visible (HDMI) |
| HDMI shows the loading picture during a reset | `rtl/host/hng64_fbsel.sv`, `fb_base`; `rtl/video/hng64_fbout.sv`, `live` | while the board is in reset (a new epoch, the OSD's Reset) the scaler is given 640 x 480 at 0x30000000, Pinedra's loading picture, not black as the analog output has | black, or the last frame, if the ARM side wants it | `sim/core_tb`: `fb_live` after the first frame; the switch back is by reading | visible (HDMI) |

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
| The SDRAM at CL2 and a 2-clock tRCD at 125 MHz, whose reads missed setup by 1.8 to 2 ns and were let pass | `9ada8ca`, `9b99147` | the chip and its controller at 62.5 MHz: CL2 and tRCD are 32 ns, and the reads meet the constraint at every corner (`docs/PERF.md`, "The SDRAM at 62.5 MHz"). The chip numbers in `HyperNG64.sdc` are for a part that is not recorded; the reads have 2.5 ns or more to spare on them |
| The scaler's line address timed over two HDMI clocks (a multicycle on `sys/ascal.vhd`) | the move to Pinedra's framework | its scaler, `rtl/pinedra/own/vid_scale.sv`, timed as it is |
