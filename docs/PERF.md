# The 3D's speed

The target is 1,460 K clk3d clocks a video frame in every scene (90% of the 1,622 K a frame has at
100 MHz and 61.65 Hz; `hng64-pinedra`'s gate G4). `sams64` and `sams64_2` draw a 3D frame every two
video frames, so theirs is 2,920 K.

## How it is measured

`python scripts/bench_3d.py --jobs 12`: 21 captured frames from the seven sets, one 3D frame each,
through `sim/g3d_tb` (engine, rasteriser, bridge and DDR3 arbiter; DDR3 latency 60 clk2x, 20% of its
clocks busy). `clk3d K` is from a frame's first upload to its last write. The DDR3 model has no other
readers: the board's video and sprites also read it. Captures are from MAME 0.289.

`equal`: the picture has no pixel different from the fixed-point model's (`scripts/geom_int.py`,
`render_3d_fx.py`). The model against MAME's own frames differs in 6 to 386 pixels a frame
(rounding at texel edges, `docs/VIDEO_3D.md`).

The captures were taken from scripted play, the heaviest frames of every 60th 3D frame. Over the
target in those runs, on master: bbust2 45 of 92 frames, roadedge 13 of 74, xrally 11 of 72,
fatfurwa 3 of 92, buriki 1 of 89, sams64 0 of 38, sams64_2 0 of 48.

## Before: master's 3D

`geo` and `raster`: the clocks each is busy; they overlap.

| Capture | clk3d K | Video frames | Of the target | geo K | raster K | Triangles | Limited by |
|---|---|---|---|---|---|---|---|
| bbust2 f1950 | 2450 | 1 | 168% | 2449 | 1583 | 1611 | geometry |
| bbust2 f2000 | 1760 | 1 | 121% | 1758 | 1600 | 1557 | both |
| bbust2 f2130 | 2503 | 1 | 171% | 2213 | 2306 | 636 | both |
| bbust2 f5790 | 2537 | 1 | 174% | 1331 | 2533 | 566 | rasteriser |
| buriki f1014 | 1433 | 1 | 98% | 1325 | 1138 | 1150 | geometry |
| buriki f2255 | 1403 | 1 | 96% | 1401 | 673 | 968 | geometry |
| buriki f2500 | 1306 | 1 | 89% | 1304 | 665 | 822 | geometry |
| buriki f5250 | 1312 | 1 | 90% | 1309 | 542 | 1250 | geometry |
| fatfurwa f1320 | 1548 | 1 | 106% | 1546 | 1430 | 966 | both |
| fatfurwa f1740 | 2582 | 1 | 177% | 2580 | 666 | 2944 | geometry |
| fatfurwa f2500 | 1524 | 1 | 104% | 1224 | 1517 | 890 | rasteriser |
| roadedge f4200 | 1387 | 1 | 95% | 1385 | 1109 | 1125 | geometry |
| roadedge f4536 | 1933 | 1 | 132% | 1931 | 1491 | 1587 | geometry |
| roadedge f5010 | 1896 | 1 | 130% | 1894 | 1268 | 1691 | geometry |
| sams64 f2500 | 3069 | 2 | 105% | 2924 | 883 | 2672 | geometry |
| sams64 f4380 | 2703 | 2 | 93% | 2314 | 1179 | 2200 | geometry |
| sams64 f4500 | 2624 | 2 | 90% | 2177 | 1178 | 2095 | geometry |
| sams64_2 f3900 | 2871 | 2 | 98% | 2868 | 468 | 2088 | geometry |
| sams64_2 f4380 | 2873 | 2 | 98% | 2871 | 712 | 2111 | geometry |
| xrally f5421 | 1565 | 1 | 107% | 1562 | 1383 | 1314 | geometry |
| xrally f5661 | 1570 | 1 | 108% | 1567 | 1411 | 1344 | both |

## The steps

clk3d K a frame, each row on top of the ones above; one commit each. Every picture equal on all 21 captures after every
step. "Over the target": of the 21. Changes are in the order the profile asked for, not the plan's (A to F): fatfurwa
f1740's engine issued 1,791 K clocks of instructions, so faster slow instructions (A) could not reach the target
alone and the second engine (F) came first. Two pixels a clock (B) is after the span walker, not in it. Textures in SDRAM
(D) and a faster clock (E) were not needed.

| After | bbust2 f1950 | bbust2 f2000 | bbust2 f2130 | bbust2 f5790 | fatfurwa f1740 | fatfurwa f2500 | roadedge f4536 | sams64 f2500 | xrally f5661 | Over the target |
|---|---|---|---|---|---|---|---|---|---|---|
| before | 2450 | 1760 | 2503 | 2537 | 2582 | 1524 | 1933 | 3069 | 1570 | 12 |
| the geometry as two engines | 1672 | 1601 | 2399 | 2539 | 1303 | 1525 | 1484 | 1782 | 1403 | 6 |
| 64 commands and 64 reads a client in flight (32) | 1623 | 1556 | 2366 | 2505 | 1303 | 1492 | 1459 | 1783 | 1374 | 5 |
| a depth line read only once the frame has written it, only written beats drained, two colour lines | 1313 | 1338 | 2079 | 2234 | 1303 | 1139 | 1228 | 1737 | 1132 | 2 |
| 256 fragments waiting on each cache (128, 64) | 1307 | 1334 | 2071 | 2177 | 1303 | 1136 | 1218 | 1735 | 1124 | 2 |
| texture cache 64 KB in two ways (8 KB, direct mapped) | 1261 | 1207 | 1882 | 2126 | 1303 | 989 | 1172 | 1734 | 1075 | 2 |
| 256 spans waiting (4) | 1231 | 1181 | 1722 | 2066 | 1303 | 980 | 1148 | 1734 | 1069 | 2 |
| hidden pieces of spans dropped whole | 1169 | 927 | 1652 | 1542 | 1303 | 909 | 988 | 1708 | 904 | 2 |
| depth fills beside the test; walker searches stop early | 1148 | 834 | 1529 | 1499 | 1303 | 883 | 949 | 1691 | 868 | 2 |
| no colour clear at the start | 1149 | 817 | 1531 | 1455 | 1303 | 851 | 937 | 1691 | 867 | 1 |
| depth fills ahead of their fragment | 1144 | 818 | 1525 | 1442 | 1303 | 844 | 929 | 1684 | 861 | 1 |
| geometry a frame ahead | 1143 | 810 | 1461 | 1436 | 1301 | 841 | 928 | 1598 | 861 | 1 |
| texture line written in one clock | 1137 | 810 | 1449 | 1411 | 1301 | 839 | 924 | 1597 | 856 | 0 |
| two pixels a clock up to the texture cache, those in empty texture blocks dropped; DDR3 lines in bursts; 112 words in flight (48) | 1129 | 813 | 1125 | 1046 | 1301 | 653 | 873 | 1596 | 750 | 0 |
| two texels of a line in one clock; 16 depth lines, 128 words in flight a client (8, 64) | 1130 | 813 | 949 | 987 | 1301 | 614 | 874 | 1597 | 735 | 0 |

Tried and not kept: 16 depth lines in flight before the bursts, -1 to +2%; a depth cache of 4 KB, no
change (in `scripts/zcache.cpp`'s model 16 KB takes 1.5% off f2130's depth beats and 2.4% off f5790's).

## After

On `ae913c1`, whose timing registers changed no frame by more than 0.1%. `front` and `back`: the two geometry engines' busy
clocks.

| Capture | Before, clk3d K | After | Change | Of the target | front K | back K | raster K |
|---|---|---|---|---|---|---|---|
| bbust2 f1950 | 2450 | 1129 | -54% | 77% | 1124 | 585 | 740 |
| bbust2 f2000 | 1760 | 813 | -54% | 56% | 797 | 565 | 690 |
| bbust2 f2130 | 2503 | 949 | -62% | 65% | 754 | 585 | 947 |
| bbust2 f5790 | 2537 | 987 | -61% | 68% | 486 | 465 | 985 |
| buriki f1014 | 1433 | 713 | -50% | 49% | 688 | 422 | 461 |
| buriki f2255 | 1403 | 759 | -46% | 52% | 759 | 369 | 314 |
| buriki f2500 | 1306 | 705 | -46% | 48% | 705 | 314 | 284 |
| buriki f5250 | 1312 | 740 | -44% | 51% | 737 | 479 | 306 |
| fatfurwa f1320 | 1548 | 744 | -52% | 51% | 726 | 562 | 697 |
| fatfurwa f1740 | 2582 | 1301 | -50% | 89% | 1301 | 1126 | 512 |
| fatfurwa f2500 | 1524 | 614 | -60% | 42% | 511 | 445 | 613 |
| roadedge f4200 | 1387 | 648 | -53% | 44% | 646 | 434 | 472 |
| roadedge f4536 | 1933 | 874 | -55% | 60% | 869 | 601 | 626 |
| roadedge f5010 | 1896 | 915 | -52% | 63% | 911 | 636 | 543 |
| sams64 f2500 | 3069 | 1597 | -48% | 55% | 1512 | 954 | 538 |
| sams64 f4380 | 2703 | 1360 | -50% | 47% | 1126 | 743 | 643 |
| sams64 f4500 | 2624 | 1319 | -50% | 45% | 1061 | 701 | 639 |
| sams64_2 f3900 | 2871 | 1574 | -45% | 54% | 1564 | 796 | 338 |
| sams64_2 f4380 | 2873 | 1561 | -46% | 53% | 1554 | 806 | 454 |
| xrally f5421 | 1565 | 725 | -54% | 50% | 721 | 546 | 572 |
| xrally f5661 | 1570 | 736 | -53% | 50% | 707 | 559 | 587 |

A frame is now measured from the one before being offered to it being offered, with every upload waiting: the rate the
3D can keep up. The geometry of a frame may run while the one before is still being drawn, so a frame alone, first
upload to last write, can take longer (bbust2 f2130: 77 K before its first triangle).

What limits them: the front engine, or in bbust2 f2130 and f5790 and fatfurwa f2500 the rasteriser.

## Fit and timing

Quartus 17.0, revision `HyperNG64`. Slack is setup at the slow 1100 mV 100 C model, the one the project reports. The core has to work
from +10 to 100 C (user decision), so a build is judged on that model; Quartus's only other one is -40 C, where a miss is noted
and does not hold a build back. `SDRAM_DQ` is the SDRAM's read data, which could not close at 125 MHz and was let pass up to
`f8e9206`; it is held to like every other clock from `7dd1370` ("The SDRAM at 62.5 MHz").

| Build | ALMs of 41,910 | M10K of 553 | DSP of 112 | clk3d ns | clk1x ns | CLK_VIDEO ns | SDRAM_DQ ns |
|---|---|---|---|---|---|---|---|
| `master`'s release (`71c19f2`, seed 7) | 36,244 (86%) | 466 (84%) | 71 (63%) | | | | |
| the CPU side removed (`c9a438a`, seed 1) | 24,213 (58%) | 375 (68%) | 62 (55%) | +0.698 | +2.576 | +0.421 | -2.117 |
| the 3D to one pixel a clock (`a32b2ac`, seed 1) | 29,898 (71%) | 500 (90%) | 76 (68%) | -0.519 | +2.434 | +0.239 | -1.860 |
| two pixels a clock (`b7ac266`, seed 1) | not placed | 561 (101%) | 86 (77%) | | | | |
| the empty-block map once, three queues in MLABs (`48c4fc5`, seed 2) | 31,867 (76%) | 511 (92%) | 86 (77%) | -0.852 | +2.164 | +0.411 | -1.851 |
| walker and depth buffer registers (`b6f5731`, seed 2) | 32,156 (77%) | 512 (93%) | 86 (77%) | -0.324 | +1.902 | +0.386 | -1.838 |
| the depth banks' write without the colour side's ready (`ae913c1`, seed 2) | 31,938 (76%) | 512 (93%) | 86 (77%) | -0.460 | +1.869 | +0.343 | -1.869 |
| three more clk3d paths cut (`a951c2d`, seed 3; seeds 2 and 4 -0.337 and -0.398 on clk3d) | 31,745 (76%) | 512 (93%) | 86 (77%) | -0.171 | +2.058 | +0.332 | -1.978 |
| bank pick, bridge command and span lengths registered (`7324896`, seed 3) | 32,275 (77%) | 512 (93%) | 86 (77%) | -0.320 | +2.501 | +0.339 | -1.969 |
| the ARM's ring reader in (1,145 ALMs, with its DDR3 adaptor's 179), the depth banks in MLABs (`75cfd98`, seed 3): 387 endpoints miss, nearly all the banks' read enables | 34,195 (82%) | 481 (87%) | 86 (77%) | -0.491 | +1.918 | +0.312 | -1.969 |
| pads 1 and 2, the OSD's lines (`aed8092`, seed 1): the same misses, and clk3d's hold short by 0.012 at 100 C | 34,489 (82%) | 481 (87%) | 86 (77%) | -0.533 | +0.911 | +0.269 | -1.927 |
| the banks read every clock, two registers, the fitter's hold margin (`98ff04b`, seed 3): two endpoints miss, the walker's `pE` and the fill records' write data; five under +0.2 | 34,223 (82%) | 481 (87%) | 86 (77%) | -0.112 | +0.803 | +0.286 | -1.978 |
| the fill record through the LRU way; placement effort 3, router timing at maximum (`84e5f17`, seed 3): one endpoint misses, a depth bank's tag bit into the test; +0.206 at -40 C | 34,025 (81%) | 481 (87%) | 86 (77%) | -0.021 | +2.057 | +0.326 | -1.936 |
| the depth test's tag compare beside the depth's (`4d85be9`, seed 3): one endpoint misses, the lookup's hit into a tag's enable | 34,360 (82%) | 481 (87%) | 86 (77%) | -0.166 | +2.152 | +0.164 | -1.978 |
| 15 kHz output, a ROM read a piece in the tilemap engine (`f43a939`, seed 3): one endpoint misses, a fragment's z into the depth test | 35,099 (84%) | 483 (87%) | 86 (77%) | -0.004 | +1.693 | +0.307 | -1.978 |
| six clk3d paths cut (`30d5415`, seed 3): every clock but the SDRAM reads met; clk3d +0.079 at -40 C; the worst path the lookup's line into `used` | 34,964 (83%) | 482 (87%) | 86 (77%) | +0.145 | +1.780 | +0.257 | -1.978 |
| the fixed shifts (`a3f3bc0`, seed 5): every clock but the SDRAM reads met; clk3d +0.236 at -40 C; the worst path the span queue's `x0` into the splitter | 34,542 (82%) | 482 (87%) | 86 (77%) | +0.067 | +1.669 | +0.334 | -1.978 |
| the fill record, the fitter's HDMI margin (`2c7dd87`, seed 3): every clock but the SDRAM reads met; clk3d +0.188 at -40 C, the HDMI clock +0.510; the worst path the engine's branch into the divider | 34,626 (83%) | 482 (87%) | 86 (77%) | +0.035 | +1.698 | +0.334 | -1.936 |
| the same (`2c7dd87`, seed 5): every clock but the SDRAM reads met; clk3d +0.221 at -40 C, the HDMI clock +0.346, holds +0.154 or more; no clk3d endpoint under +0.2 | 34,531 (82%) | 482 (87%) | 86 (77%) | +0.256 | +1.250 | +0.282 | -1.978 |
| the bridge's vertex read (`919ece3`, seed 4): every clock but the SDRAM reads met; clk3d +0.450 at -40 C, the HDMI clock +0.353, holds +0.115 or more; no clk3d endpoint under +0.2 | 34,326 (82%) | 482 (87%) | 86 (77%) | +0.322 | +2.150 | +0.344 | -1.946 |
| the same (`919ece3`, seed 3): every clock but the SDRAM reads met; clk3d +0.254 at -40 C, the HDMI clock +0.321, holds +0.108 or more; the worst path the walker's probe | 34,291 (82%) | 482 (87%) | 86 (77%) | +0.157 | +1.560 | +0.193 | -1.969 |
| the divider's later magnitude (`b800efd`, seed 3): every clock but the SDRAM reads met; clk3d +0.313 at -40 C, the HDMI clock +0.471, holds +0.143 or more; the worst path the span queue's write pointer into a multiplier's enable | 34,573 (82%) | 482 (87%) | 86 (77%) | +0.160 | +2.152 | +0.211 | -1.978 |
| the same (`b800efd`, seed 4): every clock but the SDRAM reads met; clk3d +0.212 at -40 C, the HDMI clock +0.566, holds +0.124 or more; the worst path the walker's probe | 34,653 (83%) | 482 (87%) | 86 (77%) | +0.034 | +1.834 | +0.250 | -1.932 |
| the walker's bound registers (`384f5b8`, seed 3): every clock but the SDRAM reads met; clk3d +0.209 at -40 C, the HDMI clock +0.464, holds +0.115 or more; the worst path the back engine's accumulator into the divider's quotient | 34,255 (82%) | 482 (87%) | 86 (77%) | +0.195 | +1.259 | +0.274 | -1.978 |
| the store's shift waits (`d4249d1`, seed 3): every clock but the SDRAM reads met; clk3d +0.217 at -40 C, the HDMI clock +0.270, holds +0.023 or more (+0.003 at -40 C); no clk3d endpoint under +0.2 | 34,742 (83%) | 482 (87%) | 86 (77%) | +0.523 | +1.677 | +0.193 | -1.936 |
| the tile ROM cache, the tile word cache in three ways, bob (`8183158`, seed 4): every clock but the SDRAM reads met; clk3d +0.351 at -40 C, the HDMI clock +0.048, holds +0.239 or more (+0.054 at -40 C); on clk2x nothing but the SDRAM's 16 read endpoints under +0.5 | 34,756 (83%) | 540 (98%) | 88 (79%) | +0.109 | +1.281 | +0.325 | -1.978 |
| 14 clk3d cuts and four constraints (`8f02879`, seed 4; "After `8183158`" below): every clock but the SDRAM reads met; clk3d +0.167 at -40 C, the HDMI clock +0.234, holds +0.089 or more (+0.054 at -40 C); no clk3d endpoint under +0.2 | 34,911 (83%) | 540 (98%) | 88 (79%) | +0.422 | +1.233 | +0.343 | -1.948 |

The RTL of `84e5f17` with the pad line or documents only, other seeds, on clk3d: `8d2d0ae` seed 1 -0.269, `746f29b` seed 4 -0.068
(36 endpoints, the back geometry engine's `mVal` into a multiplier), `836f1f4` seed 5 -0.548 (the fill queue's pop into the bridge's
`cm_d`). A different path each seed; none met it. `f4d7fce` seed 2 ended in the fitter as `20bb3df` did.
`0bef6e5` seed 3 (15 kHz without the tilemap change) -0.187, the walker's edge value into `pS`, with a clk2x hold short by
0.307 and the HDMI clock's setup by 0.237.

A multiply now waits a clock for an operand that is the instruction before's result, as a register branch does: the
captures take 0.2% to 1.5% more clk3d clocks (fatfurwa f1740 1,320 K, 81% of a vblank), pixels equal. The cuts in the
depth buffer (the test picked by two banks, the combiner's line compare in a register, the fill records in MLABs, the
fill queue's ready out of the line read) change no clock count.

`30d5415`'s other seeds, on clk3d: seed 4 -0.190 (six endpoints, the walker's `pS` through its test against 0 into the
probe), seed 1 -0.148 (four, the back engine's `emBusy` through the engine's busy into the slot table's read address) with
the HDMI clock short by 0.341 in sys's scaler. Both paths are cut in the commit after it: the walker keeps the signs of
`pS` and `pE` in registers, and the engine's busy is registered.

`d1719a3` (those two cuts), on clk3d: seed 3 -0.448 (two endpoints, the back engine's accumulator through ASHL's right
shift into itself) and -0.197 from the register file through a branch's compare; seed 4 -0.199 (the back engine's M value
through SHLI's shift into `alu2R`) with the HDMI clock short by 0.225; seed 1 ended in the fitter as `20bb3df` did. The
commit after it makes ASHL, SHLI and SHRI shift by one of the amounts their program uses (two to twelve), picked one-hot:
no clock count changes.

`d1719a3` seed 2: -1.287 on clk3d, the largest miss of these builds, from the 3D bridge's command queue (its ready, made
from the synchronised pointer's count) through the bridge's pick into the texture block copy, placed 49 rows away; -0.430
from the bridge's idle compare into the frame sequencer; -0.350 in the texture cache's miss queue. The queue's ready
and the bridge's idle are registers in the commit after `a3f3bc0`.

`a3f3bc0` (the fixed shifts): seed 5 meets every clock but the SDRAM reads, clk3d +0.067 (+0.236 at -40 C), 34,542 ALMs;
seed 3 -0.117 on clk3d, three endpoints from the depth buffer's lookup (a fragment's x through the pick of its set's tags,
the compare and the hit, and a fill record through the victim's dirty bits) into the pending slots, with a clk3d hold
short by 0.023. The commit after `4bf4d9b` reads the set's tags as the fragment is registered and frees a clean pending
slot a clock later.

`4bf4d9b` (the bridge's ready and idle) seed 4: -0.089 on clk3d, 16 endpoints from the victim's beat mask through its
test for zero and the fill's start into the banks' read address, and a clk3d hold short by 0.047, a queue's write pointer
into its MLAB as in `a3f3bc0` seed 3. The commit after `70d2869` keeps "the mask is not zero" in a register and has the
fitter work to a hold 0.15 ns longer (`HyperNG64.sdc`).

`70d2869` (the lookup's registered set): seed 3 -0.490 on clk3d, 69 endpoints in the back engine's divider, a compare of
72 bits and then the subtract's enable; seed 5 clk3d +0.082 with CLK_VIDEO short by 0.011 on one endpoint, not named
(the report kept only clk3d's paths). `27eb9ad` makes the divider's step one subtract in two halves.

`a502d6c` (the fill's start, the hold margin): seed 4 -0.110 on clk3d, 12 endpoints from the fill record's queue (an
MLAB) through the fill's start into the banks' read address, clk3d hold +0.150; seed 6 clk3d +0.212, CLK_VIDEO +0.387,
clk3d hold +0.004, with the HDMI clock short by 0.152 in sys's scaler (`o_hcpt` to `o_sync`). The commit after `27eb9ad`
registers the fill record after its queue and has the fitter work to an HDMI clock 0.3 ns shorter and a CLK_VIDEO
0.1 ns shorter.

`27eb9ad` (the divider) seed 3: clk3d +0.347, CLK_VIDEO +0.238, with the HDMI clock short by 0.021 on five endpoints of
the scaler's `o_vcpt_pre3`, before the fitter's margin on it.

`2c7dd87` seed 4: -0.020 on clk3d, 17 endpoints from the depth read's request through the bridge's pick and take into
the front engine's next vertex request; the HDMI clock +0.443. The commit after it holds an untaken vertex read in a
register in the bridge, so its ready is that register empty.

`2c7dd87` seed 6: the HDMI clock short by 0.130 with the fitter's margin on it (the scaler's `o_hcpt` into `o_vcpt_pre`
and `o_vcpt_pre2`, nine endpoints), clk3d -0.008 on two endpoints of the walker's probe, and a clk3d hold short by 0.007,
the texture cache's fill queue's write pointer into its MLAB, with the fitter's 0.15 ns on it. Seeds 3 and 5 are in the
table: two of this commit's four seeds meet every clock but the SDRAM reads.

`919ece3` seed 5: -0.043 on clk3d, three endpoints from the back engine's accumulator through the negate into the
divider's remainder, and a clk2x hold short by 0.355, not named (the report left that clock's holds out); the HDMI clock
+0.551. Seeds 3 and 4 are in the table. The commit after it takes the accumulator as it is and makes its magnitude a clock
later, in the divide's shift step.

`919ece3` seed 6: -0.026 on clk3d, four endpoints from the walker's `pE` through the lookahead's bound tests and the jump
into the add of a lookahead edge value; CLK_VIDEO +0.116, the HDMI clock +0.400. Two of this commit's four seeds meet
every clock but the SDRAM reads. The commit after `b800efd` keeps those bound tests in registers beside the lookahead.

`384f5b8` seed 5: -0.370 on clk3d, seven endpoints from the front engine's M value through the forward into b, the add
of the immediate and the test for a left shift into the store's shift amount; the HDMI clock +0.401. Seed 3 is in the
table. In the commit after it STV and STVW take b unforwarded and wait a clock for it, as the multiply does: no change
in the 23 captures' clock counts.

`384f5b8` seeds 4 and 6 also meet every clock but the SDRAM reads: clk3d +0.015 (the texture cache's entry into its
`newer` RAM's read enable) and +0.033 (the fill record's slot into the release), CLK_VIDEO +0.331 and +0.247, the HDMI
clock +0.371 and +0.095, holds +0.136 and +0.108 or more. Three of this commit's four seeds.

`d4249d1`: seed 4 also meets every clock but the SDRAM reads, clk3d +0.039 (the render buffer's fragment x into a set's
tag), CLK_VIDEO +0.330, the HDMI clock +0.097, holds +0.152 or more. Seed 5 -0.028 on clk3d, 11 endpoints from the
span's ready through the walker's advance and `moved` into the lookahead's write enable, and -0.016 from the texture
cache's waiting fragment through the tag compare, the miss and the load into its `newer` RAM's read enable; the HDMI
clock +0.180. The commit after it writes the lookahead on a moved clock too (it is made again after), and reads the
texture cache's RAMs every clock with what they gave at the load kept beside them.

`d4249d1` seed 6 also meets every clock but the SDRAM reads: clk3d +0.015 (a stage's ready into the texture cache's data
RAM's read enable), CLK_VIDEO +0.260, the HDMI clock +0.055, holds +0.209 or more. Three of this commit's four seeds.

`5af08cc` (the lookahead's write, the texture cache's RAM reads): seed 3 meets every clock but the SDRAM reads, clk3d
+0.135 (+0.057 at -40 C), CLK_VIDEO +0.362, the HDMI clock +0.381, holds +0.102 or more, 34,202 ALMs. Seed 4 -0.281 on
clk3d, from the render buffer's input valid through its end-of-frame test into `fs`, and -0.265 from the texture cache's
waiting fragment through the tag compare, the miss and the way into its fragment queue's RAM; the HDMI clock +0.520. The
commit after it tests the frame's end on a registered "the pipe was empty a clock ago" and puts the judged fragment in
a register ahead of the queue: within 0.1% in the 23 captures' clock counts.

`5af08cc` seed 5: -0.040 on clk3d, one endpoint from the texture cache's waiting fragment through the compare with the
last allocation, the tag compare and the miss into a tag RAM's write enable. Seed 6: -0.346 on clk3d, from the span
queue's pointers through its ready and SpanParams' stages' readies into SpanParams' input register's enable; the HDMI
clock short by 0.395 in sys's scaler and a clk3d hold short by 0.003. One of this commit's four seeds meets timing. The
commit after `c6b6a9d` settles the compare with the last allocation as the fragment is loaded, and gives SpanParams a
registered ready from the queue's room.

`c6b6a9d` seed 4 meets every clock but the SDRAM reads: clk3d +0.331, CLK_VIDEO +0.197, the HDMI clock +0.387, clk1x
+0.697, holds +0.137 or more, 34,692 ALMs. `5bacd53` seed 3 meets them too: clk3d +0.085 (the bridge's depth read
count into the texture block's beat), CLK_VIDEO +0.258, the HDMI clock +0.253, holds +0.131 or more, 34,700 ALMs. Its
seed 4 is -0.244 on clk3d, from the span stream's valid through the walker's choice of the next probe into the sign of
its start bound (`pSneg`), and seed 5 -0.001 on the same register from the probe's edge value. Seed 6: clk3d +0.070,
the HDMI clock -0.389 in sys's scaler (`o_vcpt_pre3`) and a clk3d hold -0.059. One of its four seeds meets timing.

`3440bae` (tile VRAM's cache, 25 M10K: 507 of 553): seed 4 meets every clock but the SDRAM reads, clk3d +0.028 (the
front engine's divider; -0.057 at -40 C), CLK_VIDEO +0.317, the HDMI clock +0.344, clk1x +1.561, holds +0.129 or more,
34,533 ALMs. Seed 3 is -0.053 on clk3d, from the bridge's vertex read count into the texture block's beat. The commit
after it has the walker wait in place after a triangle's last row: it went on down the rows below until SpanParams was
through, and `drained` reached the next row's probe and the sign of its start bound (-0.244, `5bacd53` seed 4). Pixels
equal on the 24 captures, clock counts within 0.1% (`debug/step_lastrow.json`).

`3440bae` seed 5 is -0.066 on clk3d, from the walker's probe edge value into the sign of its end bound (`pEneg`).
`d038273` (the walker's wait) seed 3 is -0.083, from the walker's `probe_x` into `aS_2`; the commit has no other build.

`fb848bf` adds the tile ROM cache (17 M10K, 334 ALMs), the tile word cache in three ways (42 M10K where it had 25) and
bob, which takes two more DSP blocks and 126 ALMs in sys's scaler. Its ROM cache's three small queues were asked for as
MLABs and came out as registers: 41,271 ALMs in seed 4 and 41,458 in seed 3, clk3d -0.804 and -2.657. `8183158` has
them in M10K, and its seed 4 is the row above. Its seed 3 is -0.022 on clk3d, eight endpoints from the front engine's
`reqRValid` into the pop register of the render buffer's write queue; the HDMI clock +0.038.

### After `8183158`

From here a build is judged on both 100 C models, slow and fast: every clock met, setup and hold, but clk2x's
setup at the SDRAM's read registers. The check the builds above were read with left out every clk2x line, its holds
too. All 99 reports were read again for holds at 100 C: no build recorded above as met has one short. A clk2x hold was
short in `0bef6e5` seed 3 (0.307), `919ece3` seed 5 (0.355) and `fb848bf` seed 3 (0.220), builds that missed clk3d too.

The cuts, each for a path that missed or was the worst of a build. Pixels are equal on `scripts/bench_3d`'s 25 captures
after every one, and `scripts/video_regress.sh` passed (302) on every one (`a55f19c` with `b309683`):

| Commit | What | The path | clk3d clocks |
|---|---|---|---|
| `e8d0441` | the bridge's vertex request through two registers, its read limits in registers; the walker's `pS` and `pE` set as the triangle is taken | `8183158` seed 3 -0.022, `3440bae` seed 3 -0.053, `d038273` seed 3 -0.083 | +0.03% in all, +0.11% at most (roadedge f4536) |
| `08e40ea` | the walker's inside and receding tests in registers | `3440bae` seed 5 -0.066 | the same |
| `057d2d1` | the sequencer acts on the copy's and the frame's end from their registers | the worst of `e8d0441` seed 3, +0.120 | the same |
| `d363cc6` | the triangle queue's cut test and the slot pointer's decode in registers; the receding tests set in Decide | `08e40ea` seed 4 -0.497, -0.018, -0.049 | a clock more on two captures |
| `a66c1b8` | the bridge's pick is a register, chosen the clock before | the worst of `d363cc6` seed 4, +0.023; a miss in three earlier seeds | +0.02% in all, -0.09% to +0.16% |
| `5910463` | the divide's operands load while it waits in E; the span splitter's length from one subtract | `d363cc6` seed 5 -0.514 (34 endpoints), -0.130 | the same |
| `dd99d58` | the rasteriser's busy in three registers | `5910463` seed 4 -0.014 | the same |
| `a46ee1d` | the indexed read's bypass tested without the address's carry chain | `bb72d86` seed 4 -0.078 | the same |
| `05fdb58` | the rasteriser's triangle input register ready when empty | `a46ee1d` seed 4 -0.302 (16 endpoints) | -0.10% to +0.05% |
| `05f03b5` | the walker's span-visible test in a register | `d95afa7` seed 3 -0.015 | the same |
| `76189a4` | the multiplier takes W's value from copies of its own | `05f03b5` seed 3 -0.255 (37 endpoints) | the same |
| `a788c19` | a span's offsets made ahead of the walker's skid register | `76189a4` seed 3 -0.084 | the same |
| `a55f19c` | the alu2 result register loads on every clock of step 0 | `76189a4` seed 4 -0.062 | the same |
| `8f02879` | the engine's branch-pending register kept where it is written (`dont_retime`) | `b309683` seed 3 -0.205, and `76189a4` seed 4's paths | no logic change |

Over all of them the 25 captures take 0.06% more clk3d clocks, from -0.09% (roadedge f2060) to +0.16% (roadedge f4200).
sams64 f2500, the heaviest, takes 1,617,028 of a frame's 1,622 K (1,616,279 at `8183158`).

The constraints (`HyperNG64.sdc`), the first four for the fitter only:

- `a30d39c`: a hold 0.4 ns longer between clk1x and clk2x. One register-to-register crossing between them was short
  of its hold at 100 C in `fb848bf` seed 3 (0.220) and `a66c1b8` seed 3 (0.338). With it the smallest hold between the
  two is +1.326 ns (`a30d39c` seed 3), where it was +0.528 (`5910463` seed 5); none has missed since.
- `bb72d86`: clk3d's hold margin from 0.15 to 0.25 ns, for `5910463` seed 3 (-0.022, a queue's write pointer into its
  MLAB). `76189a4` and `8f02879` seed 5 still ended 0.007 and 0.043 short, SpanSplit's stage register into its queue's
  MLAB. The builds' smallest clk3d hold at slow 100 C has a median of 0.138 ns with 0.15 (15 builds) and 0.142 with
  0.25 (21), so the margin does not govern these paths. Ten of the 99 builds have one, 0.001 to 0.059 short. `c8d05a1` is for them.
- `b309683`: a clk1x hold margin of 0.15 ns, for `76189a4` seed 4 (-0.065, the ARM host's data queue's write pointer
  into its MLAB).
- `c8d05a1`: 0.4 ns of data delay more than the hold asks at an MLAB's write data and address registers
  (`set_min_delay`). In `8f02879` seed 5 the nine such paths under +0.2 all end in the MLAB column X25, where the clock
  is 0.66 ns later than at the driving register (0.38 or less into the other columns). With it clk3d's smallest hold
  at those registers is 1.25, 1.22 and 0.92 ns in seeds 3, 4 and 5 (0.33, 0.31 and -0.043 in `8f02879`'s): the fitter
  gives more than is asked, and adds 4,030 ns of clk3d routing for hold where it added 2,190 (seed 4). Seeds 3 and 4
  missed clk3d's setup, which `8f02879`'s had met; three seeds do not say whether that is the constraint's cost. 0.1 ns
  was committed (`36aa63d`) and not built; the value is back at 0.4.
- `d95afa7`: two HDMI clocks for sys's scaler's line address, which the scaler's state machine allows
  (`docs/HACKS.md`). With bob it is a subtract into a multiplier, 5.1 of the 6.73 ns in cells; `a30d39c` and `bb72d86`
  seed 3 ended 0.007 and 0.090 short on it with every other clock met. The scaler's other paths are timed as before:
  `a46ee1d` seed 4 was 0.095 short from `o_hcpt` into `o_vcpt_pre2`.

The builds, slow 100 C; "hold" is the smallest at either 100 C model:

| Build | Seed | Result | clk3d | clk1x | CLK_VIDEO | HDMI | hold | ALMs | What missed |
|---|---|---|---|---|---|---|---|---|---|
| `e8d0441` | 3 | met | +0.120 | +1.624 | +0.235 | +0.065 | +0.133 | 34,599 |  |
| `e8d0441` | 4 | met | +0.291 | +1.798 | +0.246 | +0.154 | +0.105 | 34,623 |  |
| `08e40ea` | 3 | met | +0.226 | +1.876 | +0.261 | +0.062 | +0.089 | 34,764 |  |
| `08e40ea` | 4 | missed | -0.497 | +1.691 | +0.154 | +0.128 | +0.132 | 34,808 | clk3d: the triangle queue's read pointer through the cut compare into the sequencer; cut in `d363cc6` |
| `057d2d1` | 3 | met | +0.080 | +2.291 | +0.164 | +0.099 | +0.087 | 34,638 |  |
| `057d2d1` | 5 | met | +0.077 | +1.527 | +0.024 | +0.117 | +0.135 | 34,746 |  |
| `d363cc6` | 3 | met | +0.215 | +1.172 | +0.241 | +0.189 | +0.104 | 34,817 |  |
| `d363cc6` | 4 | met | +0.023 | +0.908 | +0.365 | +0.267 | +0.019 | 34,784 |  |
| `d363cc6` | 5 | missed | -0.514 | +1.457 | +0.092 | +0.145 | -0.054 | 34,764 | clk3d: the front engine's branch forward into the divider's remainder, 34 endpoints; a clk2x hold short by 0.054; cut in `5910463` |
| `a66c1b8` | 3 | missed | +0.350 | +1.835 | +0.197 | +0.213 | -0.338 | 34,788 | a hold from clk1x to clk2x short by 0.338, the host's DDR3 write data into the arbiter; `a30d39c` |
| `a66c1b8` | 4 | met | +0.196 | +1.665 | +0.325 | +0.076 | +0.125 | 34,871 |  |
| `5910463` | 3 | missed | +0.255 | +1.778 | +0.266 | +0.120 | -0.022 | 34,642 | a clk3d hold short by 0.022, the render buffer's line queue's write pointer into its MLAB |
| `5910463` | 4 | missed | -0.014 | +1.709 | +0.241 | +0.284 | +0.098 | 34,711 | clk3d: the setup's state into the registered busy; cut in `dd99d58` |
| `5910463` | 5 | met | +0.168 | +1.747 | +0.233 | +0.232 | +0.124 | 34,750 |  |
| `a30d39c` | 3 | missed | +0.373 | +1.360 | +0.244 | -0.007 | +0.095 | 34,642 | the HDMI clock: the scaler's line address; `d95afa7` |
| `bb72d86` | 3 | missed | +0.093 | +0.623 | +0.308 | -0.090 | +0.134 | 34,862 | the HDMI clock: the scaler's line address; `d95afa7` |
| `bb72d86` | 4 | missed | -0.078 | +1.353 | +0.285 | +0.298 | +0.100 | 34,846 | clk3d: the front engine's indexed read's bypass into `mVal`; cut in `a46ee1d` |
| `bb72d86` | 5 | met | +0.417 | +1.738 | +0.199 | +0.042 | +0.092 | 34,904 |  |
| `a46ee1d` | 4 | missed | -0.302 | +0.648 | +0.198 | -0.095 | +0.081 | 34,984 | clk3d: the walker's left edge row through the setup's ready into the triangle queue's pop, 16 endpoints, cut in `05fdb58`; the HDMI clock: the scaler's `o_hcpt` into `o_vcpt_pre2` |
| `a46ee1d` | 5 | met | +0.233 | +1.451 | +0.125 | +0.171 | +0.093 | 34,853 |  |
| `d95afa7` | 3 | missed | -0.015 | +1.604 | +0.245 | +0.249 | +0.101 | 34,825 | clk3d: the walker's left edge row through the span-visible test into its state; cut in `05f03b5` |
| `05fdb58` | 4 | met | +0.075 | +1.433 | +0.282 | +0.390 | +0.111 | 34,778 |  |
| `05fdb58` | 5 | met | +0.124 | +1.427 | +0.233 | +0.059 | +0.057 | 34,850 |  |
| `05f03b5` | 3 | missed | -0.255 | +1.618 | +0.189 | +0.185 | +0.079 | 34,798 | clk3d: the back engine's W value into the multiplier, 37 endpoints; cut in `76189a4` |
| `05f03b5` | 4 | met | +0.246 | +1.423 | +0.309 | +0.345 | +0.115 | 34,891 |  |
| `05f03b5` | 5 | met | +0.501 | +1.725 | +0.314 | +0.101 | +0.126 | 34,708 |  |
| `76189a4` | 3 | missed | -0.084 | +0.996 | +0.279 | +0.261 | +0.108 | 34,886 | clk3d: the walker's output row into SpanParams' input register; cut in `a788c19` |
| `76189a4` | 4 | missed | -0.062 | +0.883 | +0.193 | +0.060 | -0.065 | 34,825 | clk3d: the front engine's taken test into alu2R's enable, cut in `a55f19c`; a clk1x hold short by 0.065, `b309683` |
| `76189a4` | 5 | missed | +0.120 | +1.508 | +0.104 | +0.341 | -0.007 | 34,859 | a clk3d hold short by 0.007, SpanSplit's stage register into its queue's MLAB |
| `a788c19` | 3 | met | +0.324 | +1.298 | +0.323 | +0.348 | +0.092 | 34,752 |  |
| `b309683` | 3 | missed | -0.205 | +1.069 | +0.233 | +0.002 | +0.132 | 34,911 | clk3d: the front engine's taken test into GETA's attribute write, two endpoints; `8f02879` |
| `b309683` | 4 | met | +0.103 | +1.217 | +0.283 | +0.192 | +0.098 | 34,757 |  |
| `b309683` | 5 | met | +0.241 | +1.715 | +0.404 | +0.355 | +0.102 | 34,832 |  |
| `8f02879` | 3 | missed | +0.215 | +1.498 | +0.266 | -0.247 | +0.089 | 34,900 | the HDMI clock: sys's `vs` into its output register at the pin, a 6.6 ns route |
| `8f02879` | 4 | met | +0.422 | +1.233 | +0.343 | +0.234 | +0.089 | 34,911 |  |
| `8f02879` | 5 | missed | +0.135 | +1.645 | +0.176 | +0.195 | -0.043 | 34,747 | a clk3d hold short by 0.043, SpanSplit's stage register into its queue's MLAB |
| `c8d05a1` | 3 | missed | -0.232 | +1.453 | +0.216 | -0.051 | +0.090 | 34,900 | clk3d: the render buffer's `pD_y` through the miss queue's write into the tags' enables, 15 endpoints; the HDMI clock: sys's `de` into its output register at the pin |
| `c8d05a1` | 4 | missed | -0.001 | +1.988 | +0.335 | +0.398 | +0.075 | 34,911 | clk3d: the back engine's register file write enable into `brPending` |
| `c8d05a1` | 5 | met | +0.363 | +1.655 | +0.138 | +0.189 | +0.097 | 34,747 | |

20 of these 39 builds meet timing. A build that misses now misses on one path, or a few of one kind, 0.3 ns or less, a
different one each time; two kinds are not cut and come back: the HDMI clock in sys (`a46ee1d` seed 4, `8f02879` and
`c8d05a1` seed 3; nine of the 74 builds with the fitter's 0.3 ns on it, two of them on the line address), and the
engines' register file or W value into the multiplier (+0.029 in `76189a4` seed 4, +0.120 in seed 5). The clk3d hold
from a register into an MLAB has `c8d05a1`'s constraint, on three builds.

`8f02879`'s three seeds all meet clk3d's setup (+0.215, +0.422, +0.135), the only one of these commits built with
three seeds for which they do. Its seed 4 is in the table at the top; `b309683` seed 5 is the other build with no clock
under +0.2 and nothing short at -40 C. `c8d05a1` seed 5, the same RTL, has nothing short at -40 C either (clk3d +0.171,
holds +0.051 or more) and is the one handed on for the board.

`20bb3df` (seed 1), the RTL of `48c4fc5`, ended in the fitter without a design error ("ended unexpectedly"); cause not found.

### With Pinedra's framework

`3d68342` has Pinedra's framework in the place of `sys/`, the picture for HDMI written to DDR3, and the ARM's panel. Pixels are
equal on `scripts/bench_3d`'s 25 captures after each cut; `scripts/video_regress.sh` passed (309) on `b4c5291`, `11141f2` and
`6a1f3cb`.

| Commit | What | The path | clk3d clocks |
|---|---|---|---|
| `3c3a24a` | the fitter works to an HDMI clock 0.3 ns shorter | `3d68342` seed 5 -0.326 | |
| `928146a` | the engines' forwarding tests without the start-up writes; MIN and MAX with a class bit of their own | `b4c5291` seed 5 -0.618, -0.452 | the same |
| `ce660a9` | one compare for every register branch, the kind from registers | `b4c5291` seed 5 -0.811, `3c3a24a` seed 4 -0.840, seed 3 -1.239 | the same |
| `11141f2` | the link's room through a register of the front engine's own | `b4c5291` seed 5 -0.343 (12 endpoints) | under 0.1% on every capture |
| `28c8508` | one row register for the walker's cursors | `3c3a24a` seed 4 -0.452 | the same |
| `6a1f3cb` | LOG2's sign in a register; the bypassed depth tests in a register each; the wrap bytes load outside the reset | `3c3a24a` seed 3 -0.603, -0.090, -0.265 | the same |

| Build | Seed | Result | clk3d | clk1x | CLK_VIDEO | HDMI | hold | ALMs | What missed |
|---|---|---|---|---|---|---|---|---|---|
| `3d68342` | 5 | missed | +0.002 | +1.421 | +0.230 | -0.326 | +0.004 | 33,054 | the HDMI clock: the scaler's line memories into its multipliers' input registers, 4 endpoints |
| `b4c5291` | 5 | missed | -0.811 | +1.478 | +0.214 | +0.365 | +0.117 | 32,968 | clk3d: the register file through the branch compares into `brPending`, and four kinds more |
| `3c3a24a` | 3 | missed | -1.239 | +1.900 | +0.154 | +0.517 | +0.078 | 32,950 | clk3d: `brPending`; `slowA` into `slowR`, 11 endpoints; the reset into the wrap bytes, 14; the bypassed depth test |
| `3c3a24a` | 4 | missed | -0.840 | +0.887 | +0.247 | +0.287 | +0.079 | 32,999 | clk3d: `brPending`; the walker's state into the probe's row, 3 endpoints |
| `11141f2` | 5 | missed | +0.061 | +1.131 | +0.141 | -0.079 | +0.119 | 33,219 | the HDMI clock: the same path as `3d68342`, 8 endpoints |
| `6a1f3cb` | 5 | met | +0.422 | +1.775 | +0.265 | +0.190 | +0.133 | 33,200 | |
| `1fd19b4` | 5 | missed | -0.215 | +1.469 | +0.159 | +0.066 | +0.117 | 33,139 | clk3d: the walker's `deadL` into `pIn`, 2 endpoints |
| `11061e2` | 4 | missed | +0.072 | +1.119 | +0.295 | -0.013 | +0.131 | 33,248 | the HDMI clock |
| `11061e2` | 1 | met | +0.422 | +1.391 | +0.131 | +0.002 | +0.114 | 33,161 | |
| `f8e9206` | 1 | met | +0.375 | +1.205 | +0.209 | +0.200 | +0.124 | 33,258 | |

`6a1f3cb` seed 5 has nothing short at -40 C either (clk3d +0.244, holds +0.134 or more). It is the only seed of that
commit that was finished. The scaler's path is one route from a memory to a DSP block with no logic in it, in a file kept as
upstream has it: it was the HDMI clock's worst in `3d68342`, `11141f2` and `6a1f3cb`, and is not cut.

`1fd19b4` has Pinedra's Video page and the framework's other features, and `11061e2` the same RTL: 529 M10K, two more than
`6a1f3cb`. The 3D's RTL is unchanged, so `bench_3d` was not run again. `11061e2` seed 1 has nothing short at -40 C but the
SDRAM's reads (clk3d +0.138, holds +0.030 or more); its smallest margin at 100 C is the HDMI clock's 0.002, the scaler's `xs` into `ra`, one endpoint. Seed 3 gave
no result: `quartus_fit` ended unexpectedly in both tries (error 293007), for a reason not found.

`f8e9206` adds the light gun's border, in the 2D video alone: 528 M10K. Seed 1 has nothing short at -40 C but the SDRAM's
reads (clk3d +0.307, HDMI +0.139, holds +0.087 or more). No other seed of it was finished.

"met" in this table means every clock but clk2x's setup, which was not looked at beyond its worst path, the SDRAM's reads.
`11061e2` seed 1 has 13 more endpoints short there: the panel's left and right edges from the window's register, -1.918 and
-0.699. `f8e9206` seed 1's total, -29.903, is more than its 16 read registers can make at -1.814, so it has others too.

### The SDRAM at 62.5 MHz

The chip and its controller on clk1x, the chip's clock 13 ns after it, and the reads held to the constraint like every other path.

| Commit | What | Why |
|---|---|---|
| `9ada8ca` | the controller at 62.5 MHz; a tile VRAM miss answered from the burst's first half; accesses overlap | at 125 MHz no capture phase passes both setup and hold |
| `9b99147` | the PLL's counters for it; the panel's and border's edges from the window's own registers; the 3D's scroll in a register | `9ada8ca` changed the values the PLL file states and not the counters it is made from, and gave the chip 125 MHz; clk2x -1.655 and -1.371 |
| `7dd1370` | clk1x on a global network | `4bd3817` seeds 4 and 5 had it on a regional one, and 10 of the 16 read registers out of their I/O cells: reads -9.990, -9.690 |

| Build | Seed | clk3d | clk1x | clk2x | CLK_VIDEO | HDMI | SDRAM reads, setup / hold | SDRAM commands, setup / hold | hold | ALMs |
|---|---|---|---|---|---|---|---|---|---|---|
| `7dd1370` | 1 | +0.456 | +0.711 | +0.447 | +0.471 | +0.252 | +2.926 / +3.189 | +8.011 / +1.962 | +0.133 | 33,248 |

At 100 C, the worse of the slow and fast models; at -40 C nothing is short either (holds +0.083 or more). 528 M10K, 84 DSP blocks.
`scripts/video_regress.sh` passed (319) on `9b99147`. In `sim/core_tb` the longest line is `roadedge` f2060's flipped, 3,667 of 3,840
clocks (3,421 in `f8e9206`), none late in the picture; one line of that case is not run while its frame loads (none in `f8e9206`).

## Whole runs

`scripts/survey_3d.py` runs frames of a 6,000-frame scripted run of each set, not checked against the model. Every 60th 3D
frame (505 of them) had missed bbust2 f2078 to f2112, at up to 2,235 K. Every 12th (2,055 frames), with the texture
line step's build: only bbust2 over a frame's 1,622 K, the other sets at most 1,301 K a video frame. That stretch by step, clk3d K:

| After | f2078 | f2090 | f2100 | f2106 | f2118 |
|---|---|---|---|---|---|
| texture line written in one clock | 1761 | 1831 | 1938 | 2235 | 1543 |
| two pixels a clock, empty blocks dropped | 1668 | 1672 | 1676 | 1828 | 1382 |
| DDR3 lines in bursts | 1425 | 1463 | 1476 | 1621 | 1212 |
| two texels of a line in one clock | 1339 | 1320 | 1368 | 1502 | 1099 |
| 16 depth lines in flight | 1286 | 1269 | 1317 | 1452 | 1048 |

Every 12th 3D frame of all seven on `ae913c1`, 2,485 of them, heaviest a video frame: bbust2 1,451 K, fatfurwa 1,301 K,
roadedge 924 K, sams64_2 897 K, buriki 779 K, xrally 765 K, sams64 687 K.

Every 3D frame of bbust2 f1940-1971, f2070-2133, f4630-4661 and f5784-5831 (176) on `ae913c1`: 1,470 K at most.

f2106 has 1,680 K pixels in its spans, 63% of them transparent texels, and 86 K depth lines fetched for the 620 K that are not.

**DDR3 on the board has not been measured with this core.** At 150 clk2x of latency instead of 60, bbust2 f2106 takes 1,586 K;
at 30, 1,447 K. KonamiHornet measured 15 clocks of its 64 MHz on average and 174 at worst on the board (its
probe D), about 30 clk2x on average.

The 2D depends on it more: the tiles and sprites read a word a command. In `sim/core_tb` every capture's longest line is the
mixer's 3,083 of 3,840 clocks at latency 60 and with two clocks more a read command (`+gap=2`); with four, buriki f1014's lines
are late and its picture is wrong (`docs/VIDEO_2D.md`, a read a piece).
