# The core's port for the ARM's commands

What `rtl/host/hng64_host.sv` takes from the ring reader (`rtl/host/arm_host.sv`). The command ring, its opcodes and targets are in [`INTEGRATION.md`](../INTEGRATION.md); this
file has the port behind the reader, and what the core does with Pinedra's framework around it: HDMI's picture, the panel,
the menu. Checked by `sim/core_tb` (the port, the picture, the panel) and `sim/host_tb` (the reader).

## Writes: `hw_*`, clk1x

`hw_valid`/`hw_ready`, `hw_sel[3:0]` the target, `hw_addr[21:0]` a **word** address in it, `hw_be[3]`
for bits 31:24, `hw_wdata`. As the ring's `WRITE` (0x81), three words:

| Word | Content |
|---|---|
| 0 | [31:24] 0x81, [23:20] target, [19:16] byte enables, [19] for bits 31:24 |
| 1 | byte address in the target |
| 2 | data, as the game's 32-bit big-endian store has it |

| Target | Words | Notes |
|---|---|---|
| 0 sprite list | 0x3000 | |
| 1 sprite registers | 5 | |
| 2 video registers | 14 | taken by the video as each line's pass starts |
| 3 palette | 0x1000 | |
| 4 tcram | 24 | the window is taken on a write to byte 0x08, so send 0x04 first |
| 5 tile VRAM | 0x20000 | through a 256-word FIFO to the SDRAM, 20 clk2x clocks a word, up to 36 behind a refresh (`sim/vram_tb`) |
| 6 display list | 0x80 | any write to byte 0x200 queues it, with the wrap table as it stands |
| 7 3D control | 12 | bytes 0x00 buffer control, 0x08 scroll, 0x10-0x2F texture wrap |
| 8 set-up | 16 | below |

`hw_ready` is low while target 5's FIFO is full; while an uploaded list is being copied (targets 6 and
7, 129 clocks); while an upload has no free slot of the 32; and between the set-up's go and the end of
the board's reset.

## Set-up: target 8

Byte address, 32-bit data. Region addresses may be the ARM's (0x3xxxxxxx): the low 28 bits are used.

| Byte | Content |
|---|---|
| 0x00, 0x04 | `scrtile` address, size |
| 0x08, 0x0C | `sprtile` address, size (the size is not used) |
| 0x10, 0x14 | `textures0` |
| 0x18, 0x1C | `verts` |
| 0x20 | flags: bit 0 `init_ss64`'s `m_samsho64_3d_hack` (`sams64`, `sams64_2`), bit 1 `init_roadedge`'s `m_roadedge_3d_hack` |
| 0x3C | bit 0: go |

- It must come first and end with go. Until go the video and the 3D are in reset and the picture is black; the raster runs.
- `scrtile` and `sprtile` start on 1 MB boundaries: only the address bits from 20 up are added.
- `scrtile`'s size is a power of two. The regions are as the ROMs load them (the core undoes MAME's `init_reorder_gfx`).
- No region may reach 0x3E000000: the 3D's buffers are from there to 0x3F1FFFFF, and HDMI's picture from 0x3F400000 to
  0x3F6FFFFF.
- At go the core copies `textures0` into its blocked form (16 MB; 43 ms in `sim/g3d_tb` at DDR3 latency 60, 55 at 150; not
  measured on a board). Uploads queue meanwhile.
- `reset` (`arm_host`'s `brd_rst`) puts it back to before go. The memories keep their contents, the registers
  do not, so the ARM sends everything again.

## Commands that wait: `ev_*`, clk1x

`ev_valid` is held with the command until `ev_ready`.

| Opcode | Word 0 | Word 1 |
|---|---|---|
| 0x83 `LINE` | - | [31:16] frame, [8:0] line |
| 0x84 `VBLANK` | [16] end the 3D frame | [15:0] frame |

- **Frames** are `vid_frame`, the vblanks since power-up, 16 bits: the frame on screen after vblank N is N. It does not restart
  with `reset`. A number up to 32,767 behind is late, further is ahead.
- **`LINE` L** goes on as the video starts to render line L, two lines ahead of the beam. The registers were taken as that pass
  started, so what follows shows **from line L + 1**. MAME draws the lines before the write's `vpos` with the old value, so a
  write MAME sees at scan line V follows `LINE` V - 1.
- What follows reaches target 2 whole lines at a time. Palette, tcram and tile VRAM are read live, by the pass that is running.
- With Flip Screen on, the passes run from the bottom line up and L counts passes (`docs/HACKS.md`).
- **`VBLANK` N** goes on when vblank N has come, the sprite list has been copied and, with bit 16, the 3D frame has been ended.
  Late, it is done at the next vblank. A vblank with no `VBLANK` waiting copies nothing and ends nothing.

## Status

| Port | Control block | Content |
|---|---|---|
| `st_frames` | 0x8000 | [15:0] `VBLANK`s done, [31:16] 3D frames ended, [47:32] finished, [63:48] uploads finished |
| `st_late` | 0x8008 | [15:0] vblanks at which an ended 3D frame was not finished, [31:16] `LINE`s that were late, [47:32] line passes due before the last had ended, [63:48] line passes not run (`hng64_vtiming`'s `n_late`, `n_skip`) |
| `vid_frame` | 0x2008's count | clk2x |
| `board_reset` | | high until go |

All counts are from go. An upload is finished when the geometry engine is through with it, which may be before the frame ahead
of it is finished.

## The ring reader

`rtl/host/arm_host.sv` is the Hornet core's, changed for this core (`rtl/pinedra/PROVENANCE.md`): `LINE` and `VBLANK` on `ev_*`,
no `READ`, nine targets, this core's status and display words, tag "PH64". It runs on clk1x.

- **DDR3.** `rtl/host/hng64_host_ddr.sv` puts its master on `hng64_ddram`: a seventh reader, a word a read, and its writes into
  the one write port ahead of the 3D's. The reader is among those served first (`PRIO`), with the tile and sprite ROMs and the 3D
  line fetch: the ARM waits on its ring, and its reads are bounded by what the reader takes, a beat every four clk2x clocks at
  most. Its writes are a few a frame, and are taken while a 3D read is held (`w_free`), which the 3D's own are not.
- **Reset.** `brd_rst` is the core's `reset`: up from power-up, at a new session and at the OSD's "Reset" (option bit 0), and
  down once the arbiter has no read outstanding. The set-up and go then come first. The framework's own reset (the board's
  button, main's request, the HPS's) closes the core's memory port and holds the whole core in its power-up reset meanwhile;
  after the first since the core was loaded, the reader leaves the ARM's "HIDE" and "HOLD" words as they are.
- **Inputs.** The framework's (`rtl/pinedra/own/ctl_core.sv`): keys, the mouse, pad 0 with its two sticks (types 3 and 4) and
  option bits 63:0 go to the input ring and 0x2010. Pads 1 to 5 come as the framework's events and are passed on as they are:
  types 5, 7, 9, 11, 13 the buttons, 6, 8, 10, 12, 14 the sticks, bit 16 for the right one. A pad's bits are Pinedra's: 4 A,
  5 B, 6 X, 7 Y, 8 L, 9 R, 10 Select, 11 Start, 12 L2, 13 R2, 14 L3, 15 R3; what each is in a game is the ARM's. The sets
  have no DIP switches.
- **The analog picture.** The OSD's "Analog video" (bits 2:1) sends each frame out at 15 kHz, one field of 224 lines, or its 448
  lines at 31 kHz. Nothing the ARM sees depends on it: every line is rendered in every frame either way, so `vid_frame`,
  `LINE`'s line numbers and their times, and the vblank are the same. So with the position, the flicker filter and HDMI's wait.
- **Checked** by `sim/host_tb` against a model of the ARM, beside a reader and a writer standing for the 3D: 40 sessions of random
  commands a seed, cut off by a new epoch, the reset and bad commands; the writes and waits one for one and in order, fences
  after what precedes them, the status, identity, OSD and display words, the input ring. Four seeds are in
  `scripts/video_regress.sh`.
- **On the board.** What the ARM side has run is in the [README](../README.md). Not checked from this repository.
- **Not done.** The games' own button names come from an `.mra` the ARM side writes, not from this core. `sim/core_tb` still drives the port
  from a file (`sim/core_tb/hng64_host_file.sv`), not through the reader.

## HDMI's picture

The framework's scaler shows a picture in DDR3. `rtl/video/hng64_fbout.sv` writes it: every line of the finished picture, as
the analog output has it (flipped if Flip Screen is on, the panel on it, black outside the game's window).

| | |
|---|---|
| Buffers | three, at 0x3F400000, 0x3F500000 and 0x3F600000. Nothing of the ARM's may be in 0x3F400000 to 0x3F6FFFFF |
| Format | 512 x 448, 2,048 bytes a line, a pixel 32 bits: [23:16] red, [15:8] green, [7:0] blue |
| Shown | the last frame written whole. A frame goes into the buffer that is neither that one nor the one the scaler is reading |
| At 15 kHz | the same 448 lines of every frame: HDMI's picture is progressive whatever "Analog video" says |
| Crop | 432 or 360 of the lines, by the address and height the scaler is given; the ratio stays 4:3. At 15 kHz too |
| Before a frame | 640 x 480 at 0x30000000, 2,560 bytes a line: Pinedra's loading picture. Shown from the core's load to the first frame after go, and again while the board is in reset (a new epoch, the OSD's Reset) |

- **DDR3.** A line is two bursts of 128 words, 512 clk2x clocks apart, through a write port of `hng64_ddram`'s own that is
  served when no single write waits; 802,048 words a frame.
- **A line that cannot be stored** (both of the writer's two line stores still waiting for DDR3) is left out of that frame's
  buffer, which then has the older frame's line there. 0x40 [47:32] counts them.
- **In simulation** (`sim/core_tb`, DDR3 latency 60 clk2x, 20% of its clocks busy, a clock a word written): over the 26
  captures of the regression no pass is left out and none is late in the compared frame, with the writer as without it.
  While the bench loads the frame, `roadedge` f2060 has 21 passes begun late (21 without the writer) and f2200 has 1 (0
  without). At two clocks a word f2060 leaves one pass out, at four two (`+wcost=`). What a word costs on the board has
  not been measured.

## The panel

The ARM's 132 x 70 picture, over the finished picture on the analog output and in HDMI's buffer (`rtl/video/hng64_panel.sv`).

| Word | Written by | Content |
|---|---|---|
| 0x8010 | ARM; the core writes 0 when it is loaded and at a reset (the OSD's, the framework's), not at a new epoch | bit 0: on. [27:3]: the picture's address, 8-aligned |
| 0x8014 | core, with 0x8010 | bit 0: the core has the panel. Bit 2: it takes a program's OSD lines |

- **The picture** is RGB565, 264 bytes a row, 70 rows, the first pixel of a row at the lowest address.
- **When it is read.** 0x8010 once a frame, in the vblank, 78 lines before the first line is due (`frame_start`). A row (33
  words) as the pass of its line starts, two lines ahead of the beam: all 70 in the frame's first 80 lines, flipped or not.
  No row of an address is read after the next vblank has begun. So the ARM writes the copy not named in 0x8010 after a
  vblank and then stores its address.
- **Where.** Its top 8 lines below the top of the game's window and its right edge 8 pixels left of the window's right edge
  (tcram's window, as the display has it): top 8, right 8 where the window is the whole 512 x 448. It is not flipped with
  the picture. At 15 kHz a field has every other row.
- **Off** (bit 0 clear) it costs one read a frame.

## The border

A white outline of the picture, by which a Sinden light gun's camera finds the screen (`rtl/video/hng64_vtiming.sv`). It is
for `bbust2`, the only light gun game, and shows all the time the option is on. The core does not know the game, so the line is
in no menu but the one `bbust2`'s program gives, in the text behind its own lines (`--rest`), in the place of the Crop lines:

```
O[77],Sinden border,Off,On;
```

Without that line the bit stays 0, off. White 16 pixels wide at the sides and the bottom, 8 lines at the top, and 4 black
pixels inside it; on HDMI and the analog output alike, over the picture's own pixels and the panel, not turned by Flip Screen. While it is on, Crop
does nothing. The widths are the default of KonamiM2's core for 512 x 384; not tried with a gun. Nothing the ARM reads
depends on it. The aim and the trigger are the ARM's.

## The menu

The menu's text is `rtl/confstr.txt`, 1,024 characters in the framework's memory (`conf_rom.sv`). The core's name is "Pinedra
HyperNG64": main keeps the options in `config/Pinedra HyperNG64.CFG`, so options saved under the earlier name start at
their defaults once.

The Video page has Pinedra's words at Pinedra's bits (`fpga/confstr/pinedra.txt` there).

This table is the master list of the option word's 128 bits, each in one row. `scripts/mkmenu.py --check`, a part of the
regression, holds it against `rtl/confstr.txt` and the RTL: "core" is a bit the RTL reads. Bits 24:0 and 63 are Pinedra's to
give out (`doc/CORE.md` there). The ARM's "HOLD" word (0x68) can set bits 15:0.

| Option bits | Line | Read by |
|---|---|---|
| 0 | `T[0],Reset;` and `R[0],Reset and close OSD;` | core: the reader ends the session |
| 2:1 | Analog video: Auto, 31 kHz, 15 kHz. Auto is 15 kHz, or 31 with MiSTer.ini's `forced_scandoubler` | core |
| 4:3 | 15 kHz lines: Auto and Interlaced are interlaced; Progressive shows the frames' even lines every time | core |
| 7 | Aspect ratio: 4:3, or the whole screen | core, HDMI |
| 12:8, 17:13 | CRT left/right, 2 pixels a step; up/down, a line a step; signed | core, analog; 0x48 goes before them |
| 19:18 | CRT flicker filter: off, 3:1, 1:1 | core, the same |
| 61:25 | a program's own lines, below | the ARM (0x2010, 0x2018) |
| 62 | `R[62],Service Mode;`; with a program's own lines, theirs | the ARM (0x2018, pulsed) |
| 63 | `R[63],Quit to Pinedra Collection;` in the string's first 96 characters | Pinedra's daemon (0x2018) |
| 65 | Flip Screen | core |
| 70:69, 75:71 | Crop; Crop offset, signed, two lines | core, HDMI |
| 86:81 | the Debug page, in `HyperNG64_stp` only | core |
| 77 | the light gun's border: off, on. Not in the core's own menu: a line of `bbust2`'s ("The border") | core |
| 5, 6, 24:20, 64, 68:66, 76, 80:78, 127:87 | not used | |

Crop offset is two lines, the second added to the first: both are one signed number in the option word. Options saved by a
build before this menu keep their bits: a CPU saved as 50 MHz (bit 1) is now "31 kHz". The
games' processor is fixed at 100 MHz, by the ARM; the line for it (bit 25 in `11061e2`, which does nothing) is gone.

The menu mask (`H`, `h` in the text): bits 0 and 1 are Pinedra's daemon's, by the ARM's "HIDE" word (0x60 [15:0]), which is
ORed in. The core sets bit 2 (no Debug page) and 5 (direct video: what HDMI
alone has hidden).

**A program's own lines** (Pinedra's interface level 22, `doc/CORE.md` section 6; 0xC0 says 22): 928 words at 0x3000, a
character a word in [7:0], a 0 after the last, then a new number, not 0, in 0x60 [23:16] with the word's tag. The core copies
them over the string from character 96 on, sixteen between two polls, and starts again at a new number. They replace
everything behind the first 96 characters, so a program gives the core's own lines behind its own:
[`docs/osd_rest.txt`](osd_rest.txt), for `pinedra_osd.py --rest`, 838 characters of the 927, which leaves 89. "Service
Mode" is not in that file: it is the ARM's, at whatever bit its own lines give it. A program's lines take
bits 25 to 62; the core's own are from 65 up and are not touched by them.

## Pinedra's features

Those of Pinedra GPU `1845ca7` (`doc/FRAMEWORK_INTERFACE.md`, "FI", and `doc/CORE.md`, "CO"). "Framework": its own files, which
are used unchanged and have their benches there; none of those was run here. No row has been checked on a board or a screen
from this repository. By the ARM side's report the panel, a program's OSD lines, Service Mode and a virtual pad work on the
board with `11061e2`, and 0x40 counted no line of HDMI's picture not written.

| Feature | Here | How checked |
|---|---|---|
| HDMI: scaler, filter tables, shadow masks, screen modes, main's checks (FI 9, 24) | framework | not checked here |
| Analog: RGB, YPbPr, composite sync, sync on green, `vga_scaler`, digital I/O boards (FI 11) | framework | not checked here |
| Colour for composite and S-Video (FI 19) | framework, on this core's raster | `sim/yc_tb`: carrier within 2 Hz, burst before the picture at every position, colours within 1%. NTSC's rules only. To be judged on a real screen |
| The carrier alone, for a board with its own encoder (FI 32) | framework | not checked. To be judged on a real screen |
| Direct video (FI 9.4), the 15 kHz pixel's enable `vid_pe` (FI 28) | framework; the core gives the pixel | not checked. To be judged on a real screen |
| Interlaced field sync (FI 30) | core | `sim/core_tb`: an odd field's VSync is half a line, 3,840 clocks, from an HSync, an even one's at an HSync |
| `vid_retimed` (FI 25) | core, as the lines' or fields' kind changes, in the vblank | by reading |
| Picture position, flicker filter (CO 7; 0x48, else bits 17:8, 19:18) | core | `sim/core_tb`: exact at both ends and between, all three filters; `sim/host_tb`: the two sources. To be judged on a real screen |
| 15 kHz lines Progressive | core | `sim/core_tb`, flipped too |
| Waiting for a frame (FI 17; 0x50, 0x2008 [18:17]) | core and framework | `sim/fbsel_tb`, against a model of the output stage |
| Full screen (FI 26) | bit 7 | by reading |
| Hidden lines and held options (FI 23; 0x60, 0x68) | reader and framework | `sim/host_tb` |
| Pads 1 to 5, the mouse's extra word (FI 27) | reader | `sim/host_tb` |
| Audio, its volume and filter (FI 10) | framework | not checked here |
| Screenshots (FI 21) | not MiSTer's own: main reads memory that this framework does not write, and saves noise. 0x2008 [63:32] has HDMI's buffer, 0x180 its size, for a program to read (the ARM side's `bench/shot_on_board.py`) | `sim/host_tb`: the words |
| Identity: 0x58, 0xC0, 0x40 | reader | `sim/host_tb` |

Left out:

| Feature | Why |
|---|---|
| 50 Hz (bit 5), the program's refresh (0x70, 0x78), VSync follows HDMI (bit 6) | each changes the raster's rate, and the game's speed is the raster's: 61.65 Hz |
| CRT visible area (bits 24:20) | Pinedra's driver acts on it, not its core |
| Overlay on a turned screen (FI 31) | the framework's part is there; the core gives no turned picture, and the sets need none |
| Integer Scale, [ARC1], [ARC2] | the framework has 4:3 and the whole screen; nothing was written in their place |

**Interface level.** 0xC0 says 22, for the lines a program brings. One part below it is not there: level
18's 0x70 and 0x78 are not acted on. The core's own level is 1. The builds `3d68342` to `6a1f3cb` say 22 too, without the Video
page; their version at 0x58 is 0.1.0, and this one's 0.2.0.

**Position and flicker filter.** 0x48: [4:0] H, [12:8] V, both signed, [17:16] the filter, and "APOS" (0x534F5041) in the high
word. Without that word the options count. Taken once a frame, in the vblank. The filter acts on the interlaced picture only.

**Waiting.** 0x50: [23:0] the longest time from one HDMI frame to the next in units of 10 ns, 0 for none, and "WAIT"
(0x54494157) in the high word. HDMI's front porch goes on until the game's next frame is there, or that time has passed. It only
lengthens HDMI's frames, so it needs a screen with a variable refresh and a mode faster than 61.65 Hz: in `sim/fbsel_tb` 75 and
120 Hz modes then show each game frame once, where 75 Hz without it shows about one in five twice; a 60 Hz mode loses the same
frames either way (4 of 144). On a screen with a fixed refresh, main's `vsync_adjust` can take 61.65 Hz from the meter's
figures; that is its own and was not tried. The game's speed depends on neither.

**0x2008** [15:0] the vblank count, [17] 1: the output stage can wait, [18] it is asked to, [63:32] the buffer HDMI took last
(0x3F400000, 0x3F500000, 0x3F600000, or 0x30000000 for the loading picture). **0x40**, once a frame: [31:0] clocks of 125 MHz a
request has waited for the DDR3 port, [47:32] lines of HDMI's picture not written, both since power-up. **0x180**: "PMRF"
(0x46524D50); 0x188 [31:0] the first buffer, [47:32] 512, [63:48] 448; 0x190 2,048 bytes a line. The core writes 0 to 0x48, 0x50,
0x60 and 0x68 when it is loaded.
