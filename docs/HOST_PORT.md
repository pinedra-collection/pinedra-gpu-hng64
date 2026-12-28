# The core's port for the ARM's commands

What `rtl/host/hng64_host.sv` takes from the ring reader (`rtl/host/arm_host.sv`). The command ring, its opcodes and targets are in [`INTEGRATION.md`](../INTEGRATION.md); this
file has the port behind the reader. Checked by `sim/core_tb` (the port) and `sim/host_tb` (the reader).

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
| 5 tile VRAM | 0x20000 | through a 256-word FIFO to the SDRAM, 21-27 clk2x clocks a word |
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
- No region may reach 0x3E000000: the 3D's buffers are from there to 0x3F1FFFFF.
- At go the core copies `textures0` into its blocked form (16 MB; 43 ms in `sim/g3d_tb` at DDR3 latency 60, 55 at 150; not
  measured on a board). Uploads queue meanwhile.
- `reset` (the framework's, or `arm_host`'s `brd_rst`) puts it back to before go. The memories keep their contents, the registers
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
| `st_late` | 0x8008 | [15:0] vblanks at which an ended 3D frame was not finished, [31:16] `LINE`s that were late |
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
- **Reset.** `brd_rst` is the core's `reset`: up from power-up, at a new session and at the framework's reset (the OSD's, the
  button's), and down once the arbiter has no read outstanding. The set-up and go then come first.
- **`hps_io`.** Keys, the mouse, pad 0 with its two sticks (types 3 and 4), pads 1 and 2 with their left sticks (5 and 6, 7 and
  8) and option bits 63:0 go to the input ring and 0x2010. A pad's bits are Pinedra's: 4 A, 5 B, 6 X, 7 Y, 8 L, 9 R, 10
  Select, 11 Start, 12 L2, 13 R2, 14 L3, 15 R3; what each is in a game is the ARM's. Pads 1 and 2 send one event at a time, each with the value it has then. The
  ARM's "HIDE" word is ORed into the OSD's menu mask, of which the core uses bits 2 (the Debug page), 3 (CRT Adjust) and 5
  (direct video); bits 0 and 1 are Pinedra's daemon's. Its "HOLD" word sets option bits 15:0. The OSD has "Service Mode" (bit 62)
  and "Quit to Pinedra Collection" (bit 63), which pulse their bits (0x2018), and "CPU" (bit 1: 100 or 50 MHz), which the ARM
  reads. The core's own options are bits 65 and up. The sets have no DIP switches.
- **Checked** by `sim/host_tb` against a model of the ARM, beside a reader and a writer standing for the 3D: 40 sessions of random
  commands a seed, cut off by a new epoch, the reset and bad commands; the writes and waits one for one and in order, fences
  after what precedes them, the status, identity, OSD and display words, the input ring. Four seeds are in
  `scripts/video_regress.sh`.
- **On the board.** The ARM side ran `84e5f17` (seed 3) with its program: by its report all seven sets start and show their
  pictures, and in 45 to 60 s of attract the 3D was late at 26 vblanks in buriki, 10 to 28 in bbust2, 4 in fatfurwa and 0 in the
  other four. Not checked from this repository.
- **Not done.** The games' own button names come from an `.mra` the ARM side writes, not from this core. `sim/core_tb` still drives the port
  from a file (`sim/core_tb/hng64_host_file.sv`), not through the reader.
