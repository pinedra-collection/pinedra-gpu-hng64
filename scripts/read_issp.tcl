# Read the core's debug probes over JTAG (In-System Sources and Probes).
#
#   python scripts/read_issp.py [instance] [clear] [set N] [pulse N]
#   python scripts/read_issp.py R arm L       # then R dump: line L of the sprite engine's traffic
#
# SignalTap acquisition is GUI-only in Quartus Prime Lite 17.0 -- there are no
# *signaltap* Tcl commands -- so ISSP is what a headless workflow can drive.
#
# The probe bus layout is defined where the bus is BUILT (the issp instance in
# the top-level .sv), not here. Keep the field tables in step with it: a
# silently shifted field decodes as plausible nonsense rather than as an error.
#
# Counters typically SATURATE and count per-cycle events, so they pin almost
# immediately: `clear` first and read again for a rate.

# --- core-specific: edit for this core -------------------------------------
# One table per ISSP instance id, {name lo hi format}; format is dec, sdec
# (signed 16), hex or bit. Bit numbers index the probe bus as the RTL
# concatenates it. Add an entry to the `switch` further down for each table.
# By convention source bit 0 pulsed is the counter clear.
# HyperNG64.sv, instance F: keep in step with the bus built there.
set fields_F {
    {vblanks           0  15 dec}
    {dl_uploads       16  31 dec}
    {triangles        32  47 dec}
    {3d_queued        48  53 dec}
    {3d_state         54  57 dec}
    {3d_dl_busy       58  58 bit}
    {3d_dl_upbusy     59  59 bit}
    {ddr_inflight     60  67 dec}
    {pll_locked       68  68 bit}
    {board_reset      69  69 bit}
    {line_late        70  70 bit}
    {write_waits      71  71 bit}
    {writes           72  87 dec}
    {vblanks_done     88 103 dec}
    {frames_ended    104 119 dec}
    {frames_finished 120 135 dec}
    {uploads_done    136 151 dec}
    {vblanks_3d_late 152 167 dec}
    {lines_late      168 183 dec}
}
# HyperNG64.sv, instance D: the DDR3 port over the last frame
set fields_D {
    {req_clocks       0  21 dec}
    {busy_clocks     22  43 dec}
    {reads           44  65 dec}
    {writes          66  87 dec}
    {inflight_sum    88 119 dec}
    {frames         120 127 dec}
}
# HyperNG64.sv, instance E: the 3D's time over the last frame (clk2x clocks; clk3d clocks)
set fields_E {
    {engine_running   0  20 dec}
    {flushing        21  41 dec}
    {finishing       42  62 dec}
    {swap_wait       63  83 dec}
    {idle_empty      84 104 dec}
    {queue_full     105 125 dec}
    {clk3d_clocks   126 146 dec}
}
# HyperNG64.sv, instance V: video scheduling and DDR3 requests
set fields_V {
    {frame_start      0   0 bit}
    {line_start       1   1 bit}
    {vbusy            2   2 bit}
    {mixer_busy       3   3 bit}
    {tilemaps_busy    4   7 hex}
    {fetch3d_busy     8   8 bit}
    {sprites_busy     9   9 bit}
    {linepass_busy   10  10 bit}
    {pend            11  11 bit}
    {frame_pend      12  12 bit}
    {late_now        13  13 bit}
    {ddr_rd          14  21 hex}
    {ddr_ready       22  29 hex}
    {w_valid         30  30 bit}
    {w_urgent        31  31 bit}
    {frame_starts    32  47 dec}
    {line_starts     48  63 dec}
    {late_passes     64  79 dec}
    {late_last_frame 80  95 dec}
    {first_late_line 96 104 dec}
    {pass_max_len   105 120 dec}
    {pass_sprites   121 136 dec}
    {pass_tilemaps  137 152 dec}
    {pass_fetch3d   153 168 dec}
    {pass_mixer     169 184 dec}
    {pass_ddr_stall 185 200 dec}
    {pass_3d_writes 201 216 dec}
    {spr_fe_state   217 221 dec}
    {spr_dl_state   222 224 dec}
    {spr_records    225 227 dec}
    {spr_colours    228 233 dec}
    {spr_rows_in    234 240 dec}
    {spr_rows_asked 241 247 dec}
    {spr_ci         248 256 dec}
    {spr_ncand      257 265 dec}
}
# HyperNG64.sv, instance Q: hng64_video dbg_tq (the tilemap engines and their reply tags)
set fields_Q {
    {e_ph               0   1 dec}
    {e_pend             2   3 dec}
    {e_wait             4   5 dec}
    {e_busy             6   7 dec}
    {e_run              8   9 dec}
    {e_rrd             10  11 dec}
    {e_vrd             12  13 dec}
    {rq_n              14  15 dec}
    {rq_r              16  24 dec}
    {rq_w              25  33 dec}
    {vq_r              34  41 dec}
    {vq_w              42  49 dec}
    {e0_scroll_got     50  53 dec}
    {e0_scroll_i       54  57 dec}
    {e0_qw_r           58  64 dec}
    {e0_qw_w           65  71 dec}
    {e0_qh_r           72  78 dec}
    {e0_qh_w           79  85 dec}
    {e0_qb_r           86  90 dec}
    {e0_qb_w           91  95 dec}
    {e0_qt_w           96 100 dec}
    {e0_qa_r          101 105 dec}
    {e0_qa_w          106 110 dec}
    {e0_b_busy        111 111 bit}
    {e0_s1_v          112 112 bit}
    {e0_est           113 114 dec}
    {e0_ast           115 117 dec}
    {e1_scroll_got    118 121 dec}
    {e1_scroll_i      122 125 dec}
    {e1_qw_r          126 132 dec}
    {e1_qw_w          133 139 dec}
    {e1_qh_r          140 146 dec}
    {e1_qh_w          147 153 dec}
    {e1_qb_r          154 158 dec}
    {e1_qb_w          159 163 dec}
    {e1_qt_w          164 168 dec}
    {e1_qa_r          169 173 dec}
    {e1_qa_w          174 178 dec}
    {e1_b_busy        179 179 bit}
    {e1_s1_v          180 180 bit}
    {e1_est           181 182 dec}
    {e1_ast           183 185 dec}
}
# HyperNG64.sv, instance S: hng64_video dbg_sc, sprite pixels in the last frame
set fields_S {
    {emitted          0  19 dec}
    {passed_z        20  39 dec}
    {mixed           40  59 dec}
}
# HyperNG64.sv, instance R: one line of the sprite engine's traffic; `R arm L` then `R dump`
set fields_R {
    {data             0  63 hex}
    {n_req           64  70 dec}
    {n_rep           71  77 dec}
    {n_pix           78  85 dec}
    {armed           86  86 bit}
    {capturing       87  87 bit}
}
# ---------------------------------------------------------------------------

proc bits_to_int {s lo hi} {
    # read_probe_data returns the bus MSB-first, so index from the right.
    set n [string length $s]
    set v 0
    for {set i $hi} {$i >= $lo} {incr i -1} {
        set c [string index $s [expr {$n - 1 - $i}]]
        set v [expr {$v * 2 + ($c eq "1" ? 1 : 0)}]
    }
    return $v
}

set do_clear [expr {[lsearch -exact $argv "clear"] >= 0}]
# `set N`   : write source byte N (decimal) and leave it
# `pulse N` : write N, then 0 -- for the edge-triggered controls
set set_val -1; set pulse_val -1
set i [lsearch -exact $argv "set"];   if {$i >= 0} { set set_val   [lindex $argv [expr {$i+1}]] }
set i [lsearch -exact $argv "pulse"]; if {$i >= 0} { set pulse_val [lindex $argv [expr {$i+1}]] }

set hw ""
foreach h [get_hardware_names] { if {$hw eq ""} { set hw $h } }
if {$hw eq ""} { puts "NO JTAG HARDWARE FOUND"; exit 1 }
puts "hardware: $hw"

set dev ""
foreach d [get_device_names -hardware_name $hw] {
    if {[string match "*5CSEBA6*" $d] || [string match "*5CSE*" $d] || $dev eq ""} {
        set dev $d
    }
}
if {$dev eq ""} { puts "NO DEVICE FOUND"; exit 1 }
puts "device:   $dev"

# Query instance info BEFORE opening a session: with a session already active
# this fails with "There is already an active In-System Sources and Probes
# session started."
set insts [get_insystem_source_probe_instance_info -hardware_name $hw -device_name $dev]
if {[llength $insts] == 0} {
    puts "NO ISSP INSTANCES -- is this an instrumented build?"
    exit 1
}
foreach i $insts { puts "instance: $i" }

# Take the first instance unless one is named on the command line (a single
# argument that is not a keyword or a keyword's value).
set want ""
set skip 0
foreach a $argv {
    if {$skip} { set skip 0; continue }
    if {$a eq "set" || $a eq "pulse" || $a eq "arm"} { set skip 1; continue }
    if {$a ne "clear" && $a ne "dump"} { set want $a }
}
set idx [lindex [lindex $insts 0] 0]
set inst_id [lindex [lindex $insts 0] 3]
if {$want ne ""} {
    foreach i $insts {
        if {[lindex $i 3] eq $want} { set idx [lindex $i 0]; set inst_id $want }
    }
}

# The field table belongs to the INSTANCE. An unrecognised id stops rather
# than guesses.
switch -- $inst_id {
    F       { set fields $fields_F }
    V       { set fields $fields_V }
    S       { set fields $fields_S }
    R       { set fields $fields_R }
    Q       { set fields $fields_Q }
    D       { set fields $fields_D }
    E       { set fields $fields_E }
    default {
        puts "instance id '$inst_id' has no field table -- add one before reading it"
        exit 1
    }
}
puts "decoding instance $inst_id"

start_insystem_source_probe -device_name $dev -hardware_name $hw

# R arm L: toggle the arm bit with line L. R dump: the counts, then each request, reply and pixel
# word (sel 0, 1, 2), the line left in the source.
if {$inst_id eq "R" && ([lsearch $argv arm] >= 0 || [lsearch $argv dump] >= 0)} {
    proc rsrc {idx v} { write_source_data -instance_index $idx -value [format %X $v] -value_in_hex }
    set cur [read_source_data -instance_index $idx -value_in_hex]
    set cur [expr {"0x$cur"}]
    set line [expr {($cur >> 10) & 511}]
    set i [lsearch -exact $argv "arm"]
    if {$i >= 0} {
        set line [lindex $argv [expr {$i+1}]]
        set tg [expr {(($cur >> 19) & 1) ^ 1}]
        rsrc $idx [expr {($tg << 19) | ($line << 10)}]
        puts "armed for line $line"
    } else {
        set tg [expr {($cur >> 19) & 1}]
        set raw [read_probe_data -instance_index $idx]
        set nreq [bits_to_int $raw 64 70]; set nrep [bits_to_int $raw 71 77]; set npix [bits_to_int $raw 78 85]
        puts "rdump line $line req $nreq rep $nrep pix $npix armed [bits_to_int $raw 86 86] on [bits_to_int $raw 87 87]"
        foreach {sel n tag} [list 0 $nreq REQ 1 $nrep REP 2 $npix PIX] {
            for {set k 0} {$k < $n} {incr k} {
                rsrc $idx [expr {($tg << 19) | ($line << 10) | ($sel << 8) | $k}]
                rsrc $idx [expr {($tg << 19) | ($line << 10) | ($sel << 8) | $k}]
                set e [read_probe_data -instance_index $idx]
                puts [format "%s %3d %08X%08X" $tag $k [bits_to_int $e 32 63] [bits_to_int $e 0 31]]
            }
        }
    }
    end_insystem_source_probe
    exit 0
}

set raw [read_probe_data -instance_index $idx]
puts "raw ([string length $raw] bits): $raw"
puts ""

foreach f $fields {
    lassign $f name lo hi fmt
    set v [bits_to_int $raw $lo $hi]
    switch $fmt {
        sdec { if {$v >= 32768} { set v [expr {$v - 65536}] }; puts [format "  %-16s %d" $name $v] }
        hex  { puts [format "  %-16s 0x%08X" $name $v] }
        bit  { puts [format "  %-16s %s"     $name [expr {$v ? "yes" : "no"}]] }
        default { puts [format "  %-16s %d"  $name $v] }
    }
}

# write_source_data takes a BINARY STRING unless -value_in_hex is given; a
# decimal "8" is silently rejected. Every write goes through this, in hex.
proc write_src {idx v} { write_source_data -instance_index $idx -value [format %X $v] -value_in_hex }
if {$set_val >= 0}   { write_src $idx $set_val;   puts "source set to $set_val (reads back 0x[read_source_data -instance_index $idx -value_in_hex])" }
if {$pulse_val >= 0} { write_src $idx $pulse_val; write_src $idx 0; puts "source pulsed $pulse_val" }

if {$do_clear} {
    # Source bit 0 is the counter clear, by convention; the counters are
    # deliberately not reset by the core's own reset.
    write_src $idx 1
    write_src $idx 0
    puts "\ncounters cleared"
}

end_insystem_source_probe
