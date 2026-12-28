# `rtl/pinedra` and `rtl/host/arm_host.sv`: provenance

`input_bridge.sv` and `sync_fifo.sv` are copied unmodified from the Hornet core
(`pinedra-gpu-hornet`, `rtl/pinedra/`, commit `8e22141958d7b2d933b7ce0c66b539daf7bcd3c5`), which has
them unmodified from [Pinedra GPU SPEC VR2](https://github.com/pinedra-collection/pinedra-gpu-spec-vr2),
`rtl/core/` (LGPL-3.0, `COPYING.LESSER` beside them; the GPL-3.0 it refers to is this repository's
`LICENSE`). Blobs `842836525f3c61206fc985e15c22f324ba8c969c` and
`e7be935696dcdbc3fb59a07c1ab330634d7788f6`. The bridge's debug and field words are given as zeros,
so it writes 0 at 0x2020-0x2037 after each display word and never writes 0x2038.

`rtl/host/arm_host.sv` is the Hornet core's `rtl/mister/arm_host.sv` (GPL-3.0-or-later) at the same
commit, blob `fd0aa9f55cf73b8579e508ec61675a199f5c07da`, changed for this core:

| Change | Why |
|---|---|
| `LINE` (0x83) and `VBLANK` (0x84), given out on `ev_*` and held until `ev_ready` | `hng64-pinedra`'s `docs/INTERFACE.md` |
| `READ` (0x82) and the `hr_*` port removed; the opcode stops the ring as any unknown one does | nothing reads the board back |
| `hw_sel` of four bits; `WRITE` and `COPY` take targets 0 to 8 | nine targets |
| The status words are `st_frames` (0x8000) and `st_late` (0x8008), given whole | this core's counts |
| The display word's count is the video's own `vid_frame`, its buffer 0; no word at 0x8010 | no framebuffer of the ARM's, no panel |
| `TAG` "PH64" | |
| Pads 1 and 2, each with its left stick, as events 5 to 8, one at a time | three players, a gun each (`bbust2`); the Hornet core sends pad 1's buttons only |
| The FIFOs' store is `hng64_mlab` | the Hornet core's is its CPU's `sharc2_lutram`, the same `altdpram` |

To take a later version of the Hornet file, make the same changes to it and run `sim/host_tb`.
