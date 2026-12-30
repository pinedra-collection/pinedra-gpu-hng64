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
| 0x3F40_0000, 3 MB | video | HDMI's picture: three buffers of 512 x 448, a megabyte apart (`docs/HOST_PORT.md`, "HDMI's picture"). Read by the framework's scaler through the HPS's first memory port |

`DDRAM_ADDR` has one driver, `rtl/memory/hng64_ddram.sv`, on the HPS's second memory port behind the framework's guard
(`rtl/pinedra/own/mem_guard.sv`). The 3D writes only 0x3E000000-0x3F1FFFFF; the ring reader writes the control block and the
fences' addresses, anywhere in 0x30000000-0x3FFFFFFF (`docs/HOST_PORT.md`); the picture writer (`rtl/video/hng64_fbout.sv`)
writes 0x3F400000-0x3F6FFFFF in bursts of 128 words, which go when no single write waits. Its readers, in
`rtl/hng64_core.sv`: 0 `scrtile`, 1 `sprtile`, 2 `verts`, 3 textures, 4 depth, 5 the 3D line for display, 6 the ring reader,
7 the ARM's panel. Readers 0, 1 and 5 feed a line that must be ready in time and go first (`PRIO`), as do 6, on which the
ARM waits, and 7; 2, 3 and 4 keep the order of the 3D's one command queue (`ORD`).

Regions are stored at the size MAME declares, filled with its erase byte, as the ROMs load them, before `region_post_process`'s
byte swap. MAME's `init_reorder_gfx`, which interleaves `scrtile`'s halves in 32-byte units, is undone by address in
`rtl/video/hng64_video.sv`.

**Why the tile ROMs are in DDR3.** `scrtile` and `sprtile` are 32 or 64 MB each and are read every line; `sams64_2`'s four regions
are 168 MB. A new read goes out on any clock `DDRAM_BUSY` is low, without waiting for the last, and replies come back in order.
The video's reads are single words: a tile row's four are 32, 128 and 160 bytes apart. The 3D reads textures in
bursts of 4 and depth lines in bursts of 8 (`LEN`), with at most 112 words asked for and not yet back (`LIMIT`).
The video's engines walk a line's addresses ahead of its pixels, so a line costs its reads plus one latency.

The tilemap engines' reads of `scrtile` go through `rtl/video/hng64_romcache.sv`: 1,024 granules in two ways of 512. A
granule holds a tile's word for two rows, so a line asks again for what the line before read, and a layer drawn small asks
for one granule many times; a request for a granule that is already on its way from DDR3 shares that read.
`sim/romcache_tb` checks it with random requests against a DDR3 of random latency.

## SDRAM, a 32 MB module

| Offset | Size | Use |
|---|---|---|
| 0x1500000 | 512 KB | tile VRAM: the ARM writes it, the video reads it every line |

The rest is free. `rtl/memory/sdram/sdram.sv` runs one transaction at a time a port, port 0 the video's reads and port 1 the ARM's
writes. It and the chip run at 62.5 MHz (`docs/PERF.md`, "The SDRAM at 62.5 MHz"). A read is a 64-bit granule, two tile words, every 8 of
its clocks: 240 in a line's 3,840 clk2x. The word that was asked for is answered when the first half is in. A word is stored
with its even byte in the low lane, so a big-endian word is byte-reversed both ways (`swap32`); `sim/video_tb` and `sim/core_tb`
write through one port and read through the other.

Tile VRAM is not on chip: it would take 410 of the 553 M10K. `rtl/memory/hng64_sdram.sv` keeps 6,144 of its 65,536 granules
in 42 M10K, three ways of 2,048, and answers a read from them a clock, in order; a granule it does not hold is fetched from
the chip. A layer's line reads mostly the tiles of the line before, so the chip is read for the tiles a line adds. Each
way has its own index: the first keeps apart a map's 128 tiles of a row and its 128 of a column, the other two spread tiles
a fixed step apart (`docs/VIDEO_2D.md`, "Tile words from a cache"). A fetch takes a way with nothing at its place, else
each way in turn. The ARM's write goes to the chip and into the entry that holds its word, or drops that entry when it
wrote part of a word; a fetch waits for a write to its granule to end, and a granule written while it is fetched is not
kept. `sim/vram_tb` checks the port against a model with random reads and writes at once, with ways of 16 granules and at
full size, and that each index is one-to-one.

## On chip

The sprite list twice (the ARM's and the copy taken at vblank), the palette, the line buffers, the 3D's upload queue, triangle
FIFO, vertex memory and caches. The fit's figures are in `docs/PERF.md`.
