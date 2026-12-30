# Driving the core from the ARM

Everything goes through DDR3. The control block, the command ring, the fences and the input ring are Pinedra's, as `doc/CORE.md`
sections 5 and 6 of [Pinedra GPU SPEC VR2](https://github.com/pinedra-collection/pinedra-gpu-spec-vr2) describe them, and as the
[Hornet core](https://github.com/pinedra-collection/pinedra-gpu-hornet) uses them (`docs/INTERFACE.md` there). This file says
which of them this core has and what it adds. The FPGA's side of each is in [`docs/HOST_PORT.md`](docs/HOST_PORT.md).

The ARM program (the "port" below) is not in this repository. It runs the game's VR4300 code, the main board's I/O, the I/O MCU
and the sound, and sends the core every write the game makes to the video and the 3D.

![One frame between the ARM and the FPGA](docs/frame.svg)

## What the core gives and what it does not

- The picture: 512 x 448 at 61.65 Hz. On the analog output by default at 15 kHz, interlaced as on the board: each game frame
  goes out as one field of 224 lines, the even and the odd in turn (16.28 kHz). The OSD's "Analog video" has the 448 lines at
  31 kHz (32.55 kHz) instead. HDMI has all 448 lines of every frame either way, through Pinedra's scaler, at 4:3. The frame
  count, `LINE`, `VBLANK` and the status words are the same in both.
- Pinedra's framework around it (`rtl/pinedra/own`): its OSD, its loading picture until the first frame, the port's sound
  through MiSTer's audio device, which the port mixes itself. [`docs/HOST_PORT.md`](docs/HOST_PORT.md), "Pinedra's features",
  lists what is wired, what is not, and how each was checked.
- The pads, keys, mouse and OSD options, in the input ring; a program's own OSD lines.
- A panel for the port's overlay, 132 x 70, over the picture.
- No read-back of anything it was sent, no real-time clock, no NVRAM.

## Memory map

The core's window is 0x3000_0000 to 0x3FFF_FFFF. Every address a command gives is taken as 0x3000_0000 plus its low 28 bits.

| Range | Written by | Use |
|---|---|---|
| 0x3100_0000, 64 KB | both | Control block |
| ring, where 0x20 says | ARM | Command ring. The port has 1 MB at 0x3180_0000 |
| anywhere below 0x3E00_0000 | ARM | Data the `COPY` commands take, and the four graphics regions, where the set-up says. Largest set: 168 MB (`sams64_2`) |
| 0x3E00_0000 to 0x3F1F_FFFF | core | Blocked textures, the depth plane, two colour planes ([`docs/MEMORY.md`](docs/MEMORY.md)). Nothing of the ARM's may reach it |
| 0x3F40_0000 to 0x3F6F_FFFF | core | HDMI's picture, three buffers of 1 MB ([`docs/HOST_PORT.md`](docs/HOST_PORT.md), "HDMI's picture"). Nothing of the ARM's |
| 0x3000_0000, 1.2 MB | Pinedra's daemon | The loading picture, 640 x 480, shown on HDMI until the first frame after go and while the board is in reset |
| the panel, where 0x8010 says | ARM | 132 x 70 RGB565, two copies. The port has them at 0x31A0_0000 and 0x31A0_8000 |

A 32-bit data word holds the game's value: bit 31 is the first byte in the VR4300's order. Two words share a 64-bit beat, the
lower address in the low half.

The SDRAM (a 32 MB module) holds tile VRAM only, written through target 5.

## Control block

Pinedra's words, as this core has them:

| Offset | Written by | Here |
|---|---|---|
| 0x10 | core | Tag "PH64" (`0x34364850`) in the low word, this core's level (1) in the high word |
| 0x18 | core | Commands executed; bit 33: an unknown command was seen, and the ring has stopped |
| 0x20 | ARM | Ring address and size in words |
| 0x30 | ARM | Ring tail [19:0] and epoch [31:20], one 32-bit store |
| 0x38 | core | Ring head [19:0], and the epoch taken in [43:32]. The high word is 0xFFFFFFFF until one is |
| 0x40 | core | [31:0] clocks of 125 MHz a request has waited for the DDR3 port, [47:32] lines of HDMI's picture not written. Once a frame |
| 0x48 | ARM (daemon) | The analog picture's position and flicker filter, with "APOS" in the high word. The core writes 0 when it is loaded |
| 0x50 | ARM (daemon) | HDMI waits for a frame: the longest time in 10 ns, with "WAIT" in the high word. The core writes 0 when it is loaded |
| 0x58 | core | Core version: major, minor, patch, 16 bits each |
| 0x60, 0x68 | ARM (daemon) | OSD lines hidden, OSD options held. The core writes 0 to both when it is loaded. 0x60 [23:16]: the number of a program's OSD lines |
| 0xC0 | core | Low word: Pinedra's interface level 22 in [15:0], this core's level in [31:16]. High word: the tag again |
| 0x180 | core | Frame descriptor for screenshots: HDMI's first buffer, 512 x 448, 2,048 bytes a line |
| 0x2000, 0x2800 | core; ARM at its start | Input ring: count, then 256 events |
| 0x2008 | core | Vblank count [15:0], written at each vblank; [17] HDMI can wait for a frame, [18] it is asked to; [63:32] the buffer HDMI took last |
| 0x2010 | core | OSD options, `status[63:0]` |
| 0x2018 | core | OSD pulsed lines: bit 63 "Quit to Pinedra Collection", bit 62 "Service Mode" |
| 0x3000, 928 words | ARM | A program's own OSD lines, a character a word ([`docs/HOST_PORT.md`](docs/HOST_PORT.md), "The menu") |

The core reads 0x20 to 0x6F every 1,024 clocks of 62.5 MHz (16.4 us), whatever else it is doing.

This core's own words:

| Offset | Written by | Content |
|---|---|---|
| 0x8000 | core | [15:0] `VBLANK` commands done; [31:16] 3D frames ended; [47:32] 3D frames finished; [63:48] uploads finished |
| 0x8008 | core | [15:0] vblanks at which an ended 3D frame was not finished; [31:16] `LINE` commands that came late; [47:32] line passes that were due before the last one had ended; [63:48] line passes not run, so lines not drawn |

| 0x8010 | ARM; the core writes 0 when it is loaded and at a reset | The panel: bit 0 on, [27:3] its address. Read once a frame, in the vblank |
| 0x8014 | core, with 0x8010 | 5: bit 0 the core has the panel, bit 2 it takes a program's OSD lines |

All counts are from the set-up's go. An upload is finished when the geometry engine is through with it, which may be before the
frame ahead of it is drawn. Each word is one 64-bit write, one moment's values.

The panel is never rewritten in place: after a vblank the port writes the copy 0x8010 does not name, then stores that copy's
address with bit 0. The core reads a frame's rows in its first 80 lines. It is shown 8 lines below the top and 8 pixels left
of the right edge of the game's window, on HDMI and the analog output.

## Commands

Header: [31:24] opcode, [23:16] A, [15:0] B. Commands run in order, one after the other. **A command never wraps:** one that
would cross the ring's end is preceded by `NOP`s to the end and starts at word 0.

| Opcode | Name | Words | Content |
|---|---|---|---|
| 0x00 | `NOP` | 1 | |
| 0x05 | `FENCE` | 3 | Address, value. Written when everything before it has been taken |
| 0x80 | `COPY` | 4 | A = target; byte offset in the target; DDR3 address (8-aligned); words |
| 0x81 | `WRITE` | 3 | A[7:4] = target, A[3:0] = byte enables (bit 3 is bits 31:24); byte offset; value |
| 0x83 | `LINE` | 2 | Word 1: [31:16] frame, [8:0] line. Holds the ring until the video starts to render that line of that frame |
| 0x84 | `VBLANK` | 2 | Word 0 bit 16: end the 3D frame (the game's clear bit, tcram 0x50 bit 16). Word 1: [15:0] frame. Holds the ring until that vblank |

`READ` (0x82) is not there: like any unknown opcode it stops the ring and sets bit 33 of 0x18.

| Target | What | Game address | Words |
|---|---|---|---|
| 0 | Sprite list | 0x20000000 | 0x3000 |
| 1 | Sprite registers | 0x20010000 | 5 |
| 2 | Video registers | 0x20190000 | 14 |
| 3 | Palette | 0x20200000 | 0x1000 |
| 4 | Transition control (tcram) | 0x20208000 | 24 |
| 5 | Tile VRAM | 0x20100000 | 0x20000 |
| 6 | Display list; a write to byte 0x200 queues it | 0x20300000 | 0x80 |
| 7 | 3D control: buffer registers, scroll, texture wrap | 0x30000000 | 12 |
| 8 | Set-up | - | 16 |

- **The ring's order is the game's write order.** The port gathers writes between two lines or uploads and sends each word once,
  with its last value.
- The sprite clear registers (0x2000D800, 0x2000E400) are worked out on the ARM and sent as target 0 writes.
- tcram's size word (byte 0x08) takes the window as it is written, so byte 0x04 goes first.
- The core queues 32 uploads. When the queue is full the ring waits, not the game.
- A new epoch resets the board: the video and the 3D go back to before the set-up, and the registers are lost. The memories keep
  their contents. So does the OSD's reset. The set-up and everything else are then sent again.

## Starting

1. Load the core and find the tag at 0x10. Clear the input ring's entries and set 0x2000 to 0xFFFFFFFF.
2. Put the set's `scrtile`, `sprtile`, `textures0` and `verts` in DDR3, as the ROMs load them, at the size MAME declares:
   - `scrtile` and `sprtile` start on 1 MB boundaries, and `scrtile`'s size is a power of two;
   - none reaches 0x3E00_0000.
3. Write the ring's address and size to 0x20, then the tail with a new epoch to 0x30.
4. Send the set-up, target 8, first, and its go last:

   | Byte | Content |
   |---|---|
   | 0x00, 0x04 | `scrtile` address, size |
   | 0x08, 0x0C | `sprtile` address, size |
   | 0x10, 0x14 | `textures0` |
   | 0x18, 0x1C | `verts` |
   | 0x20 | bit 0: `sams64` and `sams64_2` (MAME's `m_samsho64_3d_hack`); bit 1: `roadedge` (`m_roadedge_3d_hack`) |
   | 0x3C | bit 0: go |

   Until go the picture is black. At go the core copies `textures0` into its own layout, 16 MB, about 43 ms in simulation;
   uploads queue meanwhile.

## A frame

- **Frames** are the core's vblanks since power-up, 16 bits, at 0x2008: the frame on screen after vblank N is N.
- **`VBLANK` N** ends the game's frame. When vblank N has come the core takes the sprite list's snapshot and, with bit 16, ends the
  3D frame; then the ring goes on. Late, it is done at the next vblank and the old picture stays. A vblank with no `VBLANK`
  waiting takes no snapshot and ends nothing.
- A 3D frame that has been ended is shown from the vblank after it is finished: two colour planes, the 3D a frame behind the 2D.
  The port may run while "3D frames ended" is at most one ahead of "finished", and else waits at the vblank.
- **`LINE` L** is for 2D writes the game makes while the picture is on screen. It holds the ring until the video starts to
  render line L, two lines ahead of the beam, and what follows shows **from line L + 1**. MAME draws the lines above a write
  with the old value, so a write MAME sees at scan line V follows `LINE` V - 1. A `LINE` that has passed goes on at once and is
  counted at 0x8008.
- A `LINE`'s frame is the vblank whose picture the writes belong to: the one on screen, or the next while a `VBLANK` still waits.
- 3D commands do not depend on the scan line, so they may go ahead of a `LINE` that waits to be sent.
- A 3D frame has 1,622 K clocks of the core's 100 MHz at full speed. What the measured frames take is in
  [`docs/PERF.md`](docs/PERF.md); the count at 0x8008 says when one was late.
- The video draws a line in a pass of at most one line's time, 3,840 of its clocks. A pass that takes longer makes the next
  late ([47:32] of 0x8008), which shows nothing by itself; once passes are a whole line behind, one is left out ([63:48]) and
  its line shows an older line's pixels. Both counts should stay at 0: a pass waits for the tile and sprite ROM and the 3D
  picture in DDR3 and for tile VRAM in SDRAM.

## Order of the ARM's stores

As for the Hornet core: data and ring words through the write-combined mapping, a flush (`dsb` and the L2 controller's Cache
Sync), then the tail through the strongly ordered mapping, all from one thread on one CPU. The tail never passes the head. A
data buffer is free again when the value of the `FENCE` after it has been written.

## Inputs

MiSTer's main program hands the pads to Pinedra's framework, and the core writes each change into the input ring in Pinedra's
format:

| Type | Content |
|---|---|
| 1, 2 | Keys, mouse |
| 3, 5, 7, 9, 11, 13 | Buttons of pads 1 to 6: bits 0-3 right, left, down, up; 4 A; 5 B; 6 X; 7 Y; 8 L; 9 R; 10 Select; 11 Start; 12 L2; 13 R2; 14 L3; 15 R3 |
| 4, 6, 8, 10, 12, 14 | Sticks of pads 1 to 6: [7:0] x, [15:8] y, [16] the right one |

What a button is in a game is the port's. The OSD's `J` line names them A to R3, and a title's own names come from the `.mra`
the port's installer writes. It is `J`, not `J1`, so that keys reach the ring.

| OSD option | Content |
|---|---|
| 2:1, 4:3, 7, 19:8 | Pinedra's Video page: analog video, 15 kHz lines, aspect ratio, position, flicker filter. The core's |
| 62, 63 | Service Mode, Quit to Pinedra Collection: pulsed, at 0x2018 |
| 15:0 | set by the daemon's "HOLD" word at 0x68. |
| 25 to 62 | a program's own lines, when it gives any (0x3000): "Service Mode" is then among them, where the program puts it |
| 65 and up | the core's own, which the ARM does not see: Flip Screen, Crop, Crop offset, and a Sinden light gun's border (77), whose line only `bbust2`'s menu has ([`docs/HOST_PORT.md`](docs/HOST_PORT.md), "The border") |

The daemon's "HIDE" word at 0x60 is ORed into the OSD's menu mask; the core uses bits 2 and 5 of it itself. MAME's sets have
no DIP switches. The core's name in MiSTer's menu is "Pinedra HyperNG64", and its settings file `Pinedra HyperNG64.CFG`.

## Checked

`sim/host_tb` runs the reader against a model of the ARM: random sessions of commands, cut off by new epochs, resets and bad
commands, with every write and wait compared one for one and in order. `sim/core_tb` replays captured frames through the port
and compares the picture with the model's. What has run on a board is in the [README](README.md).
