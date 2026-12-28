#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Every captured frame, RTL against the software model: every enabled tilemap layer, the sprite
# layer, the mixer, the 2D block end to end, the rasteriser, the 3D, and the whole core driven by
# ring commands, plain and flipped; and the ring reader against a model of the ARM. RUN FROM THE REPO ROOT.
#
#     scripts/video_regress.sh [set ...]        # default: every set; JOBS=8 at once
#
# The 2D model renders each capture first, so a change to it is picked up. The 3D model's part takes
# about a minute a capture and is run by hand: python scripts/bench_3d.py --prep. A set's ROM images
# must exist (scripts/rom_regions.py <set> scrtile, sprtile, textures0, verts). One line a check, the
# failures again at the end.
set -u
JOBS=${JOBS:-8}
sets=${*:-"sams64 sams64_2 fatfurwa buriki roadedge xrally bbust2"}
B=obj_verilator
LOG=$B/regress.log

for tb in tilemap_tb sprite_tb mixer_tb video_tb raster_tb g3d_tb core_tb crt_tb host_tb; do
    scripts/run_verilator.sh $tb --build || { echo "$tb does not build"; exit 1; }
done

# one check: a label, then the command; its last line is the result
check() {
    local label=$1 out rc; shift
    out=$("$@" 2>&1); rc=$?
    [ $rc = 0 ] && rc=ok || rc=FAILED
    printf '%-6s %-22s %s\n' $rc "$label" "$(printf '%s' "$out" | tail -1)"
}
export -f check

model() { python scripts/render_model.py "$1" "f$2" --dump >/dev/null || echo "FAILED $1 f$2: the 2D model"; }
export -f model

caps=()
for s in $sets; do
    for d in debug/$s-f[0-9]*; do
        [ -f "$d/raster_color.bin" ] && caps+=("$s ${d#debug/$s-f}")
    done
done
printf '%s\n' "${caps[@]}" | xargs -P "$JOBS" -L1 bash -c 'model $0 $1' | tee $LOG
python scripts/core_prep.py $(printf '%s\n' "${caps[@]}" | tr ' ' ':') >/dev/null || exit 1

{
    for c in "${caps[@]}"; do
        read -r s f <<< "$c"
        d=debug/$s-f$f rom=debug/rom/$s
        for tm in 0 1 2 3; do
            [ -f "$d/layer$tm.bin" ] && echo "$s:$f:tilemap$tm $B/tilemap_tb/Vtb_tilemap.exe +cap=$d +tm=$tm +rom=$rom-scrtile.bin"
        done
        echo "$s:$f:sprites $B/sprite_tb/Vtb_sprite.exe +cap=$d +rom=$rom-sprtile.bin"
        echo "$s:$f:mixer $B/mixer_tb/Vtb_mixer.exe +cap=$d"
        echo "$s:$f:2D $B/video_tb/Vtb_video.exe +cap=$d +srom=$rom-scrtile.bin +prom=$rom-sprtile.bin"
        echo "$s:$f:raster $B/raster_tb/Vtb_raster.exe +cap=$d +tex=$rom-textures0.bin +noblock=1"
        echo "$s:$f:3D $B/g3d_tb/Vtb_g3d.exe +cap=$d +tex=$rom-textures0.bin +verts=$rom-verts.bin"
        echo "$s:$f:core $B/core_tb/Vtb_core.exe +set=$s +frame=$f"
        echo "$s:$f:core-flip $B/core_tb/Vtb_core.exe +set=$s +frame=$f +flip=1"
    done
    # the start-up's texture blocking, once: it is 16 MB whatever the capture
    echo "sams64:2500:blocking $B/raster_tb/Vtb_raster.exe +cap=debug/sams64-f2500 +tex=debug/rom/sams64-textures0.bin"
    echo "crt-adjust $B/crt_tb/Vtb_crt.exe"
    for s in 1 2 3 4; do echo "ring-reader:$s $B/host_tb/Vtb_host.exe +seed=$s +lat=$((20 * s)) +busy=$((10 * s))"; done
} | xargs -P "$JOBS" -L1 bash -c 'check "$@"' _ | tee -a $LOG
echo "$(grep -c '^ok' $LOG) passed, $(grep -c '^FAILED' $LOG) failed"
! grep '^FAILED' $LOG
