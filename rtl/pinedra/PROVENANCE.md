# `rtl/pinedra` and `rtl/host/arm_host.sv`: provenance

## `own/`: Pinedra's framework

From [Pinedra GPU](https://github.com/catallo/pinedra-gpu), `fpga/own/`, commit
`1845ca743c76373c59ad251eee35797b5dbe99a4` (GPL-3.0; the names "Pinedra" and "Pinedra Collection" have their own terms,
`assets/branding/BRAND.md` there). It takes the place of MiSTer's `sys/`: the HPS's interfaces, the link to main, the OSD,
HDMI's scaler, the analog outputs, the sound's ring. `doc/FRAMEWORK_INTERFACE.md` there describes it.

Unchanged, the same blobs as upstream: `analog_out.sv`, `board_io.sv`, `conf_rom.sv`, `ctl_core.sv`, `ctl_system.sv`,
`dc_ram.sv`, `dv_out.sv`, `hps_ports.sv`, `main_link.sv`, `mem_guard.sv`, `osd_layer.sv`, `snd_out.sv`, `snd_ring.sv`,
`sync_comp.sv`, `vid_fetch.sv`, `vid_mask.sv`, `vid_mode.sv`, `vid_scale.sv`, `yc_enc.sv`, everything in `ip/` (Intel's
generated blocks and Pinedra's files for them, `NOTICE.md`), and `scripts/mk_yc_sin.py`, `scripts/mkconfstr.py`
(`fpga/mkconfstr.py` there). Not taken: `port_share.sv`, `probe_own.sv`, `files.qip`, `files_es2.qip`, `build.sh`.

Changed:

| File | Upstream blob | Change |
|---|---|---|
| `pinedra_top.sv` | `298490bbc8e526a9dfaaeb38aa774aa0c7c6d044` | `hng64_top` (`HyperNG64.sv`) in the place of Pinedra GPU's `core_top` and what served it (`port_share`, the reset stretcher, the frame's geometry from the core's words). The core PLL's 25 and 200 MHz outputs are not connected: the analog path's clock, its enable and the memory port's clock come from `hng64_top`. Memory port 1 and its guard run on that clock, the guard reset while the core's PLL is not locked. No ES2 profile, no second user of port 2. `vid_meter` runs on the core's 50 MHz clock and its numbers cross to the framework's clock through `hng64_xbus`. The core gives `vid_retimed`, `hdmi_wait` and the picture's base; it is given `cfg[4]`, the forced scan doubler. `sdram_dq` is `inout` and the SDRAM pins are the core's |
| `vid_geom.sv` | `5e51967e40d80cae5346ee57b9e92b0fca12820d` | `vid_ratio`: a picture 512 wide is 4:3 at 448, 432 and 360 lines (the board's pixels are not square); other sizes as upstream |
| `vid_meter.sv` | `1bbef0386b71963a6ad8fe3ec36f7011752c17bf` | a parameter for a 50 MHz clock (`STEP`): the times it reports stay in units of 10 ns |
| `pins.tcl` | `f683fcf4` (`Pinedra.qsf`) | the pin assignments of `Pinedra.qsf`, as they are there, as a file of their own |

`HyperNG64.sdc` has `Pinedra.sdc`'s constraints (blob `81e52304`) beside the core's. `scripts/pre_flow.tcl` does what
upstream's `build.sh` does before a compile.

To take a later version: copy the unchanged files, make the three changes again, and build.

## The input bridge and the ring reader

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
| The display word's count is the video's own `vid_frame`, its buffer the one HDMI took last | the core writes HDMI's picture |
| 0x48 and 0x50 polled, 0x40 written once a frame, a frame descriptor at 0x180, 0 written to 0x48 and 0x50 on a load | Pinedra's position, waiting and screenshots |
| `TAG` "PH64" | |
| 0x8010 and 0x8014 are written together at load and reset; the panel's word is read by `hng64_panel`, not here | the panel is in the video |
| Pads 1 to 5 are the framework's events (`pad_ev`), passed on as they come | the Hornet core makes them from `hps_io`'s pads |
| A program's OSD lines go out on `str_we`, `str_wa`, `str_wd`, to the framework's string memory | the Hornet core has its own |
| `warm`: a reset that is not the first leaves the ARM's OSD words | the framework's reset can come while a program runs |
| The FIFOs' store is `hng64_mlab` | the Hornet core's is its CPU's `sharc2_lutram`, the same `altdpram` |

To take a later version of the Hornet file, make the same changes to it and run `sim/host_tb`.
