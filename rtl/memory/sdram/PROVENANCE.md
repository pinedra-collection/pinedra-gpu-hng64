# `sdram.sv` — provenance and modifications

## Chain of custody

| Stage | What |
|---|---|
| Upstream | Sorgelig's `sdram.v`, GPL-3.0-or-later, from `MiSTer-devel/Arcade-Jackal_MiSTer/rtl/ram_rom/sdram.sv`. Kept beside it as `sdram_upstream_reference.sv` for diffing. |
| Then | `Arcade-Psikyo_MiSTer` — extended to burst-4 reads, so one 64-bit granule is one transaction rather than four. Proved on a DE10-nano. |
| Then | `Arcade-Fuuki_MiSTer` — carried across, the surrounding stack widened to 26-bit addresses for a 128 MB module. |
| Then | `Arcade-Seta_MiSTer` — copied from that Fuuki tree untouched. |
| Here | Copied from the Seta tree, then changed as below. |

Its own header and the Seta tree's `PROVENANCE.md` record what changed from upstream and why.
Changes made in this repository are recorded below with the reason and the evidence.

## Changed here

- **62.5 MHz, the chip's clock 13 ns behind.** At 125 MHz its read data could not meet setup and hold at every corner
  (`docs/PERF.md`, "The SDRAM at 62.5 MHz"). CL2 and a 2-clock tRCD are 32 ns each. Commands go from the state straight into the
  I/O cells' registers, and `dq_in` straight into the four lanes; the stages 125 MHz needed between them are out.
- **An access opens from `STATE_IDLE`** and the next one overlaps a read's data: a read every 8 clocks, a write every 5.
  `rd_p` counts a read's data in, `fly` marks a port that is served and not answered.
- **`half0`** follows `req0` when the first two words are in, for `hng64_sdram`'s answer to a miss.
- **A write is acknowledged with its command**, a refresh is due every 470 clocks.

`sim/common/sdram_chip_model_wide.sv` stops a bench on a command too soon after the last (`$fatal`).

## Why this controller

`docs/ROADMAP.md`, component reuse map: the SDRAM controller comes from a sibling core rather
than being written. Three fixed-priority ports (0 preempts 1 preempts 2), 64-bit burst-4 reads,
single 16-bit writes with byte lanes, 26-bit byte addressing.

## The bench model

`sim/common/sdram_chip_model_wide.sv` is from `Arcade-JalecoMS32_MiSTer`, which
widened the row address from the shared model's 8 bits to the real 13 to stop regions aliasing.
Its own header records that. It models CAS latency and burst length, so a bench that drives this
controller through it is testing the protocol, not a memory abstraction.
