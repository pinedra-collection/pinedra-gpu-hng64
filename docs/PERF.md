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
and does not hold a build back. `SDRAM_DQ` is the SDRAM's read data, which is known not to
close (`docs/HACKS.md`).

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

`20bb3df` (seed 1), the RTL of `48c4fc5`, ended in the fitter without a design error ("ended unexpectedly"); cause not found.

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

The 2D depends on it more. In `sim/core_tb`, buriki f1014's longest line takes 3,639 of 3,840 clocks at latency 60, and with
two clocks more a read command (`+gap=2`) lines are late and the picture is wrong: the tiles and sprites read a word a command.
