# MAME kludges this core reproduces

The core follows MAME, including where MAME is wrong, so the software model and the RTL reproduce MAME's guesses on
purpose. This file lists each one in the video and the 3D that touches a set: where it is in MAME, what the core does,
and what would settle the real behaviour. Those of the CPUs, the main board and the sound are the ARM program's.

This core's own approximations are not here; they are in `HACKS.md`.

Source references are to `src/mame/snk/hng64_v.cpp` unless named. MAME 0.285, commit
`5ae594bafe9`.

**Core column:** *copies* MAME; *differs* (and why); *n/a* (not in the core's scope);
*not checked*.

Every `hng64` set is `MACHINE_IMPERFECT_GRAPHICS | MACHINE_IMPERFECT_SOUND`.

## Video

MAME admits most of the mixing is guesswork. The model and the RTL copy each guess; where a
capture settles one either way it is said so here, because "copies MAME" and "known right" are
not the same claim.

| Kludge | MAME | Core | Would settle it |
|---|---|---|---|
| Video registers at start | `machine_start` fills `0x20190000`-`0x20190037` with `0xdeadbeef` (`hng64.cpp:2176`); the game reads `0x20190010` and `0x20190014` before it writes them, so MAME's trace has the fill there. | Resets them to 0: `io_tb`'s four differing reads (sams64 trace, seq 1138-1231). | A board's power-on contents. |
| Tilemap additive blending | `:595-613` `get_blend_mode`: "this is based on xrally and sams64/sams64_2 use, it could be incorrect". `tcram[0x0c]` bit 2 for layers with `tileregs` bit 5 set, bit 26 for the rest; 1 plain, 2 additive. | copies, `blend_mode()` and `hng64_mixer.sv`. **Verified against MAME** on `xrally` frame 540, a 2D-only frame: 0 of 229,376 pixels differ as transcribed, all 229,376 differ with additive forced off. | The blend bits' real meaning on hardware; the capture confirms MAME is self-consistent, not that the chip agrees. |
| Sprite blending: additive or half-alpha | `:697` `spriteblendtype = BIT(m_tcram[0x4c/4], 16)`, with the comment "would be an odd place for it, after the 'vblank' flag but...". Blended sprites (`bit 15`) are `alpha_blend_r32(..., 0x80)` when set, `add_blend_r32` when not. | copies, `render()` and `hng64_mixer.sv`. **Unverified**: no 2D-only frame in hand has a blended sprite. `fatfurwa` and `buriki` set the bits only from frame ~510, by which point the 3D layer covers the screen. | A 2D-only capture with blended sprites, or the register's real meaning. |
| Sprite groups mixed between tilemap priorities | `:838-846`: the priority walk draws one sprite group every fourth step, so a group sits between two tilemap priorities rather than above or below all of them. | copies, `render()` and `hng64_mixer.sv`. **Unverified**: `sams64` attract has groups 1 and 4, but forcing every sprite to draw last changes no pixel there, and no other 2D-only capture has sprites at all. | A 2D-only capture with sprites in two groups straddling a tilemap's priority. |
| Which fade palette a layer selects | `:337-346`: "allow one of the 2 pairs of fade values to be used (complete guess! ...)" and "which one depends on target layer? (also complete guess!)". `tileregs` bit 7 enables, bit 5 picks. | copies, `palettes()` and `hng64_mixer.sv`. | MAME's own comment says buriki's intro suggests it is wrong. A PCB capture of a fade. |
| `tcram[0x24]` bit 17 blanks the frame | `:777`: "set during transitions, could be 'disable all palette output'?" returns before anything is drawn. | copies, `render()`. Not in the RTL mixer yet; it is a frame-level gate. | A PCB capture of a transition. |
| Split-screen scroll | `:667-677`: `videoregs[0]` bit 0 draws each half of the screen with its own offset from `videoregs[0x09]`/`[0x0a]`, "used when a single tilemap gets 'split' on Buriki player entrances?". | **not implemented**; the model stops with an error if the bit is set. No frame in 1,500 of `sams64`, `fatfurwa`, `buriki`, `roadedge` or `xrally` sets it (`scripts/scan_video.py`); `xrally` sets bit 1 only. | An in-game capture of a buriki player entrance. |
| Video registers power up as `0xdeadbeef` | `hng64.cpp:2174-2177`, `machine_start`: every `m_videoregs` word but the first set to `0xdeadbeef`, a debugging fill. The BIOS read-modifies-writes registers `0x10` and `0x14` before setting them whole, so MAME keeps bits of the fill there (`0xc000`, `0x9000`, `0xe000` against `0`, `0x1000`, `0x2000` from zero). | copies, `hng64_vbus.sv` reset; with it the texture-wrap table's `0x08` fill (`:2179`, `hng64_io.sv`). | What the board's registers hold at power-up. |
| Alt 256x64 map dimensions | `:619`: `videoregs[0]` bits 25:24 select them, annotated "road edge alt 1 / alt 2". | written in the model and the RTL, **unexercised**: the bits are 0 in every frame scanned, including `roadedge`'s. | An in-game `roadedge` capture. |

<!-- Examples of the shape, from sibling cores:
| "Tokkae shadow masking (INACCURATE)" | `konamigx_v.cpp`, primodes 4 and 5: a shadow's priority is raised to the highest priority of a layer that SHD_ON excludes | copies, `mixer_shadow_setup` | The K055555 SHD_ON behaviour on hardware (MAME calls it a HACK) |
| Unhandled priority mask 0xc0: MAME draws `machine().rand()` pixels and pops a message | `ms32_v.cpp:522-526` | differs: not reproduced | — |
| Watchdog not implemented | `jaleco_ms32_sysctrl.cpp:104` | copies (ignored) | — |
| Equal z-code tie-break | No silicon source found; MAME draws back to front and skips when the stored z is lower | copies: the line buffer writes when (z, priority) is strictly lower, in RAM order | A PCB capture of two overlapping equal-z sprites |
-->

## 3D

`scripts/render_3d.py` transcribes MAME's 3D in float32 and copies every item below: it is exact
against MAME's frames (sams64 BIOS logo, frames 500-652; in-game frame 2500), which is what makes
it the reference for the fixed-point design. The RTL's column is open until that design is made;
each row says what the RTL would have to do to copy MAME. References are to `hng64_3d.ipp` unless
named. Items marked **error** make no sense as hardware and read as slips in MAME's code rather
than guesses about the board.

| Kludge | MAME | Model | Would settle it |
|---|---|---|---|
| **error:** model scale axes swapped | With packet bit `0x0040`, vertex x is scaled by `m_modelscalez`, y by `m_modelscaley`, z by `m_modelscalex` (`:383-385`). MAME's own comment says the scale is only seen on roadedge/xrally's Hyper 64 logo, at `0x100` (no scale). | Copies. | A logo frame from roadedge or xrally with a scale other than `0x100`; not in scope for the fight sets. |
| **error:** a chunk with a non-zero top byte stalls the walk | `if (chunkOffset[0] & 0xff00) continue;` (`:582`) skips the `chunkOffset += chunkLength` at the loop's end (`:951`), so the same chunk is read again for every remaining count of the block and nothing after it in the block is drawn. | Copies. | A ROM chunk with that byte set; none is known. |
| **error:** an unknown chunk type still draws | The `default` case (`:793-797`) logs and sets the length to 3, and the polygon is still marked visible and drawn, from whatever the reused polygon array held from an earlier packet. | Copies, including the reused array, except across the frames the model skips (those before the last clearing vblank). No capture has an unknown type: sams64 frames 500-5000 use 04, 05, 0e, 0f, 87, 96, 97, c7 and d7 only. | A ROM chunk of an unknown type. |
| **error:** the rasteriser's clip rectangle is 513 x 513 | `visibleArea.set(0, 512, 0, 512)` (`:1465`) is inclusive, so spans reach x = 512, and the scanline functions write `x & 511` (`:1405`, `:1437`): the pixel right of the last column lands in column 0 of the same line. Line 512 is dropped by the `scanline > 511` test. | Copies (x = 512 is written after the span, as MAME's loop order has it). | The board's frame buffer width; the 3D buffer is 512 wide in MAME's own notes. |
| Behind-camera cull tests one vertex | A triangle is dropped whole if its vertex 0 is behind the camera (`:877`), although the frustum clipper after it handles partly visible triangles; a triangle with vertex 0 in front and the others behind is clipped instead. | Copies. | A board frame with geometry crossing the camera plane. |
| Flat colour not masked | A flat polygon writes `palOffset + colorIndex` unmasked (`:1437`), so a sum past `0x7ff` sets the blend and light bits of the buffer word; textured pixels are masked to 11 bits (`:1401`). | Copies. | Flat polygons with a large palette offset on a board. |
| Perspective-correct texturing | Texture coordinates and light are divided by w per pixel (`:1347-1350`, `drawShaded`); MAME's comment says the board very likely does not do this. | Copies. | Texture swim on a board frame with a steep polygon. |
| Light added, not multiplied, and 4-bit | The 3D palette adds `intensity << 2` to each channel (`hng64_v.cpp:1288-1302`, "unlikely"), and only the top 4 bits of the interpolated light are kept (`/ 16`, `:1399`). The light itself is `dot * strength * 128 * 128`, clamped to 255 (`:835-837`); the comment's "[0.0, 2.0]" does not describe that range. | Copies. | Lit polygons on a board. |
| 3D fades with fade register 0 only | The 3D palette is built through `tcram 0x18` and its modes whatever the game wants (`hng64_v.cpp:1305-1307`, "very unlikely"). | Copies. | buriki's discipline intro, which MAME's comment says it gets wrong. |
| sams64 camera ignored | `init_ss64` sets `m_samsho64_3d_hack`, and the camera matrix is left out of the model view (`:812`); sams64 does send camera packets. | Copies. | sams64 in-game frames on a board. |
| 3D buffer stretched by 447 | The blit's vertical step is `(512 << 16) / (max_y - min_y)`, 447 for 448 lines (`hng64_v.cpp:877-881`), so the 512 buffer lines are sampled a fraction too far apart. | Copies. | A board frame; the board draws 264 lines a field, not 448. |
| **error:** the blit adds `cliprect.min_x` twice | `src[((cliprect.min_x + x) + xscroll)]` with x already starting at `min_x` (`hng64_v.cpp:904`). No effect while the whole screen is drawn in one update, as it is now. | n/a: the model draws whole frames. | None needed. |
| Float rounding decides quantised values on exact boundaries | The light kept is `(u8)(rCorrect / 16.0f)` and the texel `(int)textureS` (`:1376-1400`), both truncations of float32 results. Where the true value is a whole number - constant light at a multiple of 16, a texel coordinate on an edge - float rounding puts it either side: on sams64's logo (frame 600) 109,001 of 111,164 drawn pixels have light/16 within 0.001 of a whole number, and MAME's truncation lands below and above about equally (`docs/VIDEO_3D.md`). | Copies (it is MAME's float32). A fixed-point design gives one side consistently and differs from MAME there. | Nothing to settle: MAME's value there is noise. |
| Comment slip in the clipper | `frustum_clip_all` labels its +Y clip "W <= +X" (`devices/video/poly.h:1470`); the code clips Y. | n/a | None needed. |
