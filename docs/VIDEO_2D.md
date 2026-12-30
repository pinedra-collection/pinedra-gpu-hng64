# The 2D video, and the software model

`scripts/render_model.py` is MAME's 2D video transcribed (`hng64_v.cpp`, `hng64_sprite.ipp`): the
palette, the four tilemaps and the sprite list, from a `scripts/mame_capture.py` capture. It is
the reference the RTL is checked against, and it is only as right as MAME.

```
python scripts/mame_capture.py sams64 --frame 1200 --name attract
python scripts/render_model.py sams64 attract --diff
```

## Agreement with MAME

Pixel-exact on every 2D-only frame found, 512 x 448 (or 512 x 432):

| Capture | Differing pixels |
|---|---|
| `sams64` 400, 800, 1200 (title, attract text) | 0 |
| `buriki` 200 | 0 |
| `fatfurwa` 150, 160 | 0 |
| `xrally` 540 | 0 |
| every other capture | 3D scenes: the model has no 3D layer |

Frames with 3D differ wherever MAME's polygon buffer covers the 2D layers, which is most of the
screen in those scenes. Phase 1 checks only 2D-only frames; the 3D layer is Phase 3.

**2D-only frames are scarce, and that limits what can be claimed.** `scripts/scan_video.py`
samples every video register every frame, so a frame using a given feature is found rather than
guessed; but the 3D layer is on in almost every frame after the first hundred, and MAME offers no
way to turn it off. Four features are therefore transcribed and matched between model and RTL,
but not confirmed against MAME: sprite blending, the sprite-group mixing order, the fade-palette
choice and the `tcram` blanking bit. They are in `docs/MAME_KLUDGES.md` with what would settle
each. `xrally` and `roadedge` are out of the core's first scope but drive the same chip, and
`xrally` frame 540 is the only 2D-only frame found anywhere with additive blending on-screen.

## What the model covers

- **Palette** (`hng64_v.cpp:1279-1375`): `paletteram` 8:8:8, the eight per-region tcram
  modifiers, and the two fade palettes a tilemap can select (`tileregs` bit 7 chooses a fade
  palette, bit 5 which one).
- **Tilemaps** (`:49-685`): four maps, 8x8 or 16x16 tiles, 4 or 8 bpp, per-tile flip, the
  auto-animation mask, wrap, mosaic, all three scroll-register layouts (plain, per line, and the
  rotating "alt" one), and the priority order (0x1f down to 0x10, then the 3D layer, then 0x0f
  down to 0x00; later layers overwrite).
- **Sprites** (`hng64_sprite.ipp`): the 1,536-entry list, chaining, zoom, flip, mosaic,
  checkerboard, the z-buffer and both z-sort senses, 4 and 8 bpp, and the group/blend bits.

Not covered yet: the 3D layer, split-screen scroll modes, additive and alpha blending of
tilemaps and sprites, the `m_screen_dis` and screen-size registers.

## Two things a reader would get wrong

- **The tile ROM is reordered before use.** `init_reorder_gfx` (`hng64.cpp:1814`) interleaves the
  halves of `scrtile` in 32-byte units, because two 4bpp tiles share each 8bpp tile. Decoding the
  region as loaded produces plausible-looking nonsense; `reorder_scrtile()` in the model does it.
  `sprtile` is **not** reordered. The core cannot do the same: an `.mra` with `address=` has the
  HPS write DDR3 directly, and no `<interleave>` works in 32-byte chunks, so the region is stored
  as the ROMs load it and `hng64_video` translates the address instead.
- **The four texture regions are identical copies** and only the first is used, which is also why
  the core stores one (`docs/ROADMAP.md`, memory plan).

## Write timing, and what it decides

`scripts/write_timing.py`, 528-line frame, vblank starts at line 445 (83 lines of vblank):

| Set / state | Sprite RAM | Tile VRAM | Palette |
|---|---|---|---|
| `sams64` attract | 100% in vblank, 4% in the first 2 lines | 52% in vblank, the rest across the next ~100 lines | 100% in vblank, 70% in the first 2 lines |
| `sams64` in play | **100% in the first 2 lines after vblank start** | **0% in vblank**: all of it mid-screen, lines ~160-280 | 285 writes a frame, 91% in the first 2 lines |
| `buriki` attract | 100% in vblank | 89% in vblank, the rest mid-screen | **26% in vblank**: most of it mid-screen |

Decisions this forces, before any RTL:

- **The sprite list is snapshotted at vblank start**, into a double buffer, and the frame is drawn
  from the snapshot. The games write the list in the first two lines *after* vblank start, so a
  copy taken at that moment holds the list MAME's `screen_update` used for the same frame. Reading
  the list live would show a half-written list on every in-play frame.
- **Tile VRAM, palette and the video registers are read live, per line.** In play, `sams64` writes
  no tile VRAM in vblank at all and `buriki` writes most of its palette mid-screen: these are
  raster effects, and buffering them whole-frame would lose them. MAME cannot show them because it
  renders the whole frame once at vblank (`docs/MAME_KLUDGES.md`).
- **Comparisons against MAME captures therefore use frames whose tile VRAM and palette are written
  in vblank** (the 2D screens used above). A frame with mid-screen writes is not a fair
  comparison, and a difference there is not automatically an RTL fault.

## The scroll registers have three layouts

`tilemap_draw_roz_core_line` (`hng64_v.cpp:143-318`) picks between them per layer per line, and a
model that implements only the common one will agree with the RTL and disagree with the hardware:

| Layout | Selected by | Increments |
|---|---|---|
| Plain | `tileregs` bit 11 set, `videoregs[0]` bit 26 clear | x and y step down the screen only |
| Per line | bit 11 clear, bit 26 clear | same, from this line's four words |
| Alt, rotating | bit 26 set | `xalt`/`yalt` add a second term, so y also steps across the line |

`videoregs[0]` bit 26 is global: it changes the *meaning* of every layer's scroll words at once.
`buriki`'s title screen uses it for the rotating logo, `fatfurwa` at various points. In line mode
with bit 26 set, y steps across the line instead of down it. In line mode a line's x words are
used only when their low byte is 0, otherwise the layer's base words stand
(`hng64_v.cpp:298`); the y words are always the line's.

Two details of MAME's loops are load-bearing and neither is a per-pixel test:

- Without rotation or wrap it **skips to the first in-range pixel and stops at the first one past
  the map**, so a line cannot re-enter after leaving it.
- The mosaic run starts at the first *drawn* pixel, not at screen x 0.

## RTL: the tilemap line engine

`rtl/video/hng64_tilemap.sv` draws one line of one layer: it reads the layer's scroll entry, forms
the 16.16 steps (the one product, `line * ystep`, is a serial shift-add), then walks 512 pixels,
fetching a tile word from VRAM and up to four ROM words per tile row.

`sim/tilemap_tb` (Verilator, C++ driver) serves VRAM and the tile ROM from a capture and compares
every pixel with the model's per-layer dump (`render_model.py --dump`).

`rtl/video/hng64_sprite.sv` is the other engine: a pre-pass over the 1,536-entry list at frame
start collects the sprites that touch the frame, then each line walks them into a 512-entry
z-buffer. Its three products (`rely * dy`, `ytile * (chainx+1)`, `(dstwidth-1) * dx`) are serial
shift-adds.

`rtl/video/hng64_mixer.sv` is the third. MAME walks priority 0x1f down to 0x00, drawing the
layers at each step and one sprite group every fourth step (`hng64_v.cpp:838-846`), so a sprite
group sits *between* two tilemap priorities rather than above or below all of them. That matters
because a layer or a sprite can be additive or half-alpha, and then what is under it shows
through. The mixer therefore ranks a pixel's up-to-five contributors - four layer indices and the
sprite that won its z-buffer - by the key that walk implies, and composites them in that order.
Five palette lookups happen at once, so the palette is three dual-port M10K copies.

`sim/mixer_tb` feeds it the model's own per-layer dumps, so it checks the mixer alone against the
model's finished RGB frame.

`rtl/video/hng64_video.sv` is the block: two tilemap engines for the four layers, the sprite
engine and the 3D's line writing their line buffers at the same time, then the mixer reading
them. A tilemap engine draws layers 0 and 1 or 2 and 3, one after the other, and the other
engine's second layer when it is done first. `sim/video_tb` gives it nothing but the capture - tile VRAM, both tile ROMs, the sprite
list, the palette - and compares the whole frame, so nothing from the model sits in the middle.

Two faults only this bench could find, both in the seams rather than in any engine:

- **Every port's read latency has to be the same in every bench.** The three module benches each
  served a RAM at a different point in the C++ tick, so the same port had zero, one or two cycles
  of latency depending on which bench was running. Each module passed; the block was a pixel out.
  The contract now, stated in each module's header and served the same way everywhere: line
  buffers, tile VRAM, the sprite list and the palette all answer one cycle after the address; the
  two tile ROMs answer with `rom_valid`.
- **The sprite engine's frame-start pre-pass outlasts a line.** It walks all 1,536 entries, and
  the block reported itself idle while it ran, so line 0 could start against an unfinished
  candidate list. `busy` now covers it.

`scripts/video_regress.sh` runs all three benches over every capture and every enabled layer:

```
scripts/video_regress.sh              # 21 captures, 127 checks
```

**127 of 127 at 0 of 229,376 pixels differing**, over 21 captures of `sams64`,
`fatfurwa`, `buriki` and `xrally`: each tilemap layer, the sprites, the mixer, and the whole
block end to end. Exercised across those: 8x8
and 16x16 tiles, 4 and 8 bpp, per-tile flip, wrap and non-wrap clipping, mosaic in x and y, all
three scroll layouts including rotation, per-line scroll and zoom, auto-animation (`buriki` tm3
has 692 animated tiles, `sams64` tm2 has 186), sprite chaining, zoom, both z-sort senses, the
group and blend bits, additive and half-alpha blending, the eight tcram region modifiers and both
fade palettes.

Two paths are written but no frame anywhere exercises them: the alt 256x64 map dimensions and
split-screen scroll. Both are in-game effects of the drive boards and of `buriki` player
entrances; `scripts/scan_video.py` found neither in 1,500 frames of any of the five sets. The
model stops with an error rather than rendering split-screen wrongly.

## The per-line budget, and how it was met (Phase 2)

A frame is 528 lines at 61.65 Hz, so a line is 30.7 us: **2,880 clocks at 93.75 MHz**. The block
as Phase 1 left it took 8,912 cycles a line. Four changes, each verified against the same 127
checks, brought it inside the budget:

| | sams64 attract | buriki f900 | buriki f1200 |
|---|---|---|---|
| Phase 1: engines in turn, each stalling per fetch | 8,912 | - | - |
| Tilemap engine pipelined (issue, never wait) | 5,664 | - | - |
| Sprite engine asks for a whole chain at once | - | - | - |
| Five engines at once, behind arbiters | 2,124 | 3,771 | - |
| Sprite chain walked once, not twice | 1,688 | 2,643 | 2,880 |
| A line ahead, so the mixer overlaps the engines | **1,171** | **2,126** | **2,363** |

Worst lines are 1,573 / 2,837 / 3,150. Only buriki f1200's worst line exceeds 2,880, by 9%, and
the line ahead absorbs it: the lines around it are 500 cycles under.

The figures use the benches' placeholder latencies (8 cycles for the tile ROM, 4 for tile VRAM).
The point of the rewrite is that they no longer scale with latency the way stalling did: the
whole block stays pixel-exact with the ROM at 100 cycles, and the tilemap engine's own cost is
512 cycles plus one latency rather than one latency per tile row.

### A read a piece

The tilemap engine fetched a tile's row whole, one to four ROM words, with the tile's VRAM word, each time the walk
entered another tile or another row. fatfurwa's stage title (`THE 1st STAGE`, the play run's frames 2040 and 2070) draws
layer 3 on its side, in line mode with y stepping one to two source rows a pixel: 2,048 ROM reads and 512 VRAM reads in
a line. On the board (`84e5f17`) every second line of that screen showed an older line's pixels (the ARM side's
screenshots, `C:\hng64-build\build\shots\t7\shots\20261229_005203-screen.png`). `sim/core_tb` shows the same once
DDR3 takes longer over a command than its model did: 3,909 clocks for the longest pass of f2070 as it was, 4,929 with one
clock more a read command (`+gap=1`) and 6,945 with two, against the line's 3,840.

The engine now reads by the piece, the pixels one 32-bit ROM word gives (four at 8bpp, eight at 4bpp), and reads the
tile word once a tile. `sim/tilemap_tb`, the 77 layers of the 23 captures, pixels equal before and after:

| | before | after |
|---|---|---|
| fatfurwa f2070 layer 3, worst line: clocks | 2,624 | 1,085 |
| ... ROM reads | 2,048 | 512 |
| ... VRAM reads, mean | 357 | 47 |
| the worst layer of any capture, clocks | 2,624 | 1,085 |

The 3D picture's line (`hng64_fb3d`) went from 128 reads of a word to 16 of eight. `sim/core_tb`, the longest pass of
the 23 captures: 3,083 clocks in all of them (the mixer's own time) with no pass late, also at `+gap=2`. At `+gap=4`
buriki f1014's picture is wrong (4,323 clocks, 26 passes not run) and f5250 has 10 passes late with none left out; with
a word a read for the 3D's line, f5250's and sams64_2 f3900's pictures were wrong too
(`C:\hng64-build\core\gap_after.txt`). What DDR3 takes over a command on the board is not measured; the
counts at 0x8008 [63:32] say when a pass was late or left out (`INTEGRATION.md`).

### Tile words from a cache

roadedge's attract mode, in the canyon after `SNK PRESENTS` (frame 2200), leaves layer 2 enabled with a step of 127.8
pixels a pixel along one tile row: 520 tile words a line, each in another SDRAM granule than the one before, all of one
pen. SDRAM gave 210 granules a line (240 now) and `hng64_sdram` kept four, so a pass took three lines: 11,607 clocks in
`sim/video_tb`; in `sim/core_tb` 2,547 passes not run and 186,881 pixels wrong. On the board (`919ece3`) the count at
0x8008 rose by 114,376 passes not run in that scene (the ARM side's run, pictures
`C:\hng64-build\build\shots\t16\shots\20261229_094347-screen.png` on).

`hng64_sdram` then answered from a cache of 4,096 words, one way (`3440bae`). The capture's longest pass in `sim/core_tb`
was 3,763 clocks with none late, and 3,966 with two clocks more a DDR3 command (`+gap=2`); on the board the scene still
left out 10,128 passes in about 390 vblanks (the ARM side's run of seed 4). Two things were left:

- **Frame 2200, tile ROM.** The layer asks for up to 1,658 ROM granules a line, and with slower DDR3 the pass is over a
  line: 5,024 clocks and 874 passes not run at `+gap=4`. The engines' ROM reads now go through a cache of 1,024 granules
  (`rtl/video/hng64_romcache.sv`): 458 DDR3 reads on that line.
- **Frames 2046 to 2168, tile words.** Layer 2's scroll words are other data there (`00000001 00000003 80301a8c ...`,
  the same in every one of those frames, MAME) and the layer steps eight tiles across and eight down a pixel: 512 tile
  words a line in 135 granules, another 135 on the next line, the first again 16 lines on, 8,792 granules a frame. With
  the cache as two ways of 2,048 granules on one index, frame 2060 fetched 145 granules a line (the median) at about 15
  clocks each: 5,266 clocks the longest pass, 316 passes not run and 31,814 pixels wrong at `+gap=0`.

`hng64_sdram`'s cache is now three ways of 2,048 granules, each with its own index (`docs/MEMORY.md`); frame 2060
fetches 16 granules on the median line and 109 on the worst. And an engine that is done with its two layers takes the
other's second (`hng64_video`): layer 3 waited behind layer 2 on its engine while the first engine was idle.
`sim/core_tb`, the longest pass, passes late in the picture, passes not run; the picture is equal to the model in every
row but the last:

| DDR3 command | roadedge f2060 | roadedge f2200 |
|---|---|---|
| `+gap=0` | 3,289, 0, 0 | 3,083, 0, 0 |
| `+gap=2` | 3,405, 0, 0 | 3,083, 0, 0 |
| `+gap=4` | 3,380, 0, 2 | 3,083, 0, 0 |
| `+gap=6` | 4,495, 1, 14 | 3,603, 0, 0 |
| `+gap=8` | 5,664, 448, 635 | 4,586, 29, 3 |

The passes not run at `+gap=4` and `+gap=6` are while the bench loads VRAM, before the picture. At `+gap=6` the other
captures tried: buriki f1014 4,432 clocks, 12 late, 2 not run; buriki f5250 4,140, 2, 0; fatfurwa f2070 4,112, 62, 0;
sams64 f2500, bbust2 f5790 and xrally f5421 3,083, none late (`C:\hng64-build\core\canyon_3way.txt`). What is left at
that point is DDR3: frame 2060 asks for 385 tile ROM granules on the median line with the cache.

`scripts/video_regress.sh`: 302 passed, 0 failed; the 25 captures' longest pass is 3,083 clocks, frame 2060's 3,289
(`C:\hng64-build\core\regress33.txt`).

buriki's attract mode has a layer walking up to 188 tiles a line (frames 620 to 651, layer 2 zooming out, 512 ROM reads
a line; found by sampling the scroll words every frame in MAME). `sim/video_tb` on frame 649 has no pass over 3,082
clocks, so the bench does not show what the board counted in buriki with `919ece3` (447 passes begun late, 59 not
run); with `3440bae` the board counted 3 begun late and none not run (the ARM side's run).

What is not yet in the figures: whatever the real transport's latency turns out to be.

## How it looked before (Phase 1)

A frame is 528 lines at 61.65 Hz, so a line is 30.7 us: 2,880 clocks at the 93.75 MHz CPU clock.
The benches report cycles and fetches a line, with their placeholder ROM latency of 8 cycles:

| Engine, capture | Cycles, worst | Cycles, mean | ROM reads, worst |
|---|---|---|---|
| whole block, `sams64` attract | 10,515 | 8,912 | - |
| whole block, `buriki` f1200 | 22,471 | 11,163 | - |
| tilemap, `sams64` tm0, 8x8 4bpp | 1,235 | 1,235 | 64 |
| tilemap, `buriki` f900 tm3, 16x16 8bpp | 2,203 | 2,203 | 176 |
| tilemap, `buriki` f900 tm1, rotating | 15,317 | 3,121 | 1,556 |
| sprites, `sams64` attract | 2,948 | 1,969 | 86 |
| sprites, `buriki` f900 | 4,654 | 3,476 | 66 |

Four layers and the sprites in sequence is 20,000 cycles in the worst line against a budget of
2,880. The fetch counts say the two engines miss it for opposite reasons, and that neither is
short of bandwidth: about 800 reads a line across all five is 6.4 KB, 208 MB/s, 6% of the
DE10-nano's 3.2 GB/s DDR3, one read every 3.6 clocks.

- **The tilemap engine is latency-bound.** 176 reads at 8 cycles is 1,760 of its 2,203 cycles
  spent waiting, because it stalls on each tile-row read instead of fetching the next tile while
  emitting the current one's 16 pixels. Prefetching puts the floor at one pixel a clock, ~512
  cycles a layer, and four layers then fit in sequence. Parallel engines do not address this:
  they would stall four at once.
- **The rotating layer refetches a row per pixel**, 1,556 reads, because its y moves across the
  line and the engine keeps only the current row. Its y step is small, so a direct-mapped cache
  of 16-32 rows in one M10K brings it near a normal layer's 176.
- **The sprite engine is not fetch-bound at all**: 66 reads and 4,654 cycles, so almost all of it
  is the 512-cycle z-buffer clear, the per-sprite serial products and one clock per pixel drawn
  including overdraw. The products can become per-sprite accumulators carried line to line (adds,
  so still WORKFLOW 14), and the z-clear can overlap the previous line. What is left is overdraw,
  and that is the one place parallelism is the answer: two or four units each owning a slice of x
  with its own z-buffer bank.

This was deferred to Phase 2 by the user and is the work the table above records. The budget
also scales with whatever clock the video block gets, and a faster one competes with a CPU that
does not yet close 93.75 MHz.

