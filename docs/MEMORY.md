# Memory: what lives where

The CPUs' memories are the ARM's. What is left is the video's and the 3D's.

## DDR3, the core's window at `0x30000000`

| Range | Written by | Use |
|---|---|---|
| 0x3000_0000 to 0x3DFF_FFFF | ARM | the ARM's areas (`hng64-pinedra` `docs/INTERFACE.md`) and the set's `scrtile`, `sprtile`, `textures0`, `verts`, where the set-up says (`docs/HOST_PORT.md`) |
| 0x3E00_0000, 16 MB | 3D | the textures in blocks, copied from `textures0` at go, then read by the texture cache |
| 0x3F00_0000, 1 MB | 3D | the depth plane |
| 0x3F10_0000, 512 KB | 3D | colour plane 0, read a line at a time for display |
| 0x3F18_0000, 512 KB | 3D | colour plane 1 |

`DDRAM_ADDR` has one driver, `rtl/memory/hng64_ddram.sv`. The 3D writes only 0x3E000000-0x3F1FFFFF; the ring reader writes the
control block and the fences' addresses, anywhere in 0x30000000-0x3FFFFFFF (`docs/HOST_PORT.md`). Its readers, in
`rtl/hng64_core.sv`: 0 `scrtile`, 1 `sprtile`, 2 `verts`, 3 textures, 4 depth, 5 the 3D line for display, 6 the ring reader.
Readers 0, 1 and 5 feed a line that must be ready in time and go first (`PRIO`), as does 6, on which the ARM waits; 2, 3 and 4
keep the order of the 3D's one command queue (`ORD`).

Regions are stored at the size MAME declares, filled with its erase byte, as the ROMs load them, before `region_post_process`'s
byte swap. MAME's `init_reorder_gfx`, which interleaves `scrtile`'s halves in 32-byte units, is undone by address in
`rtl/video/hng64_video.sv`.

**Why the tile ROMs are in DDR3.** `scrtile` and `sprtile` are 32 or 64 MB each and are read every line; `sams64_2`'s four regions
are 168 MB. A new read goes out on any clock `DDRAM_BUSY` is low, without waiting for the last, and replies come back in order.
The video's reads are single words: a tile row's four are 32, 128 and 160 bytes apart. The 3D reads textures in
bursts of 4 and depth lines in bursts of 8 (`LEN`), with at most 112 words asked for and not yet back (`LIMIT`).
The video's engines walk a line's addresses ahead of its pixels, so a line costs its reads plus one latency.

## SDRAM, a 32 MB module

| Offset | Size | Use |
|---|---|---|
| 0x1500000 | 512 KB | tile VRAM: the ARM writes it, the video reads it every line |

The rest is free. `rtl/memory/sdram/sdram.sv` runs one transaction at a time a port, port 0 the video's reads and port 1 the ARM's
writes. A read is a 64-bit granule, two tile words; the video's port keeps the last four, one for each layer. A word is stored
with its even byte in the low lane, so a big-endian word is byte-reversed both ways (`swap32`); `sim/video_tb` and `sim/core_tb`
write through one port and read through the other.

Tile VRAM is not on chip: it would take 410 of the 553 M10K.

## On chip

The sprite list twice (the ARM's and the copy taken at vblank), the palette, the line buffers, the 3D's upload queue, triangle
FIFO, vertex memory and caches. The fit's figures are in `docs/PERF.md`.
