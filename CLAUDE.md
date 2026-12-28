# HyperNG64, the Pinedra core

The video and 3D of SNK's Hyper NeoGeo 64 for MiSTer. The CPUs, the I/O MCU and the sound are a program on the ARM
(`hng64-pinedra`, another repository).

## Before working

- `README.md` has the status. `INTEGRATION.md` and `docs/HOST_PORT.md` are the interface with the ARM side: a change to
  either goes to the user first.
- Work is on the branch `pinedra`, which is not pushed. `main` of `pinedra-collection/pinedra-gpu-hng64` has squashes of it,
  made when the user asks.

## Rules

- Never touch `sys/`.
- Build with `python scripts/build_staged.py`, never in the tree. Commit first; it refuses a dirty tree.
- No JTAG while Quartus runs, and the reverse. Use `scripts/read_issp.py` and `scripts/probe.py`, which take `hwlock.py`.
- This repository installs nothing on the board: the ARM project installs and starts the core.
- MAME is the reference. Follow it where it is wrong and log it in `docs/MAME_KLUDGES.md`.
- Anything approximate, stubbed or special-cased goes in `docs/HACKS.md` when written.
- Every block has a bench fed from a MAME capture. `scripts/video_regress.sh` passes before a build is handed on, and a change
  to the 3D is measured with `scripts/bench_3d.py` on every capture first (`docs/PERF.md`).
- Flip screen is one path from the OSD, verified against the unflipped frame rotated 180 degrees, not against MAME alone.
- Debug switches live on the OSD's hidden page, and probes in the `HyperNG64_stp` revision only.
- No multiplies or divides in the 2D video or the glue: shifts, masks, adds, accumulators. The 3D uses them by design.
- The core has to work from +10 to 100 C: a build is judged on the slow 100 C model.

## Style

- Comments say what the code cannot. Delete or rewrite them when they go stale.
- No dates unless load-bearing, no invented durations, no narrative.
- A hardware claim cites its evidence: screenshot path, probe readout, log line.
