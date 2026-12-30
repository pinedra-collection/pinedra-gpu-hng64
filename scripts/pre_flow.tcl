# SPDX-License-Identifier: GPL-3.0-or-later
#
# Before a compile (PRE_FLOW_SCRIPT_FILE in the .qsf; quartus_sh runs it in the project's folder
# with the flow, the project and the revision as arguments): the three files the framework's
# build.sh makes before its own, none of them in the repository.
#
#   cfgstr.mif   the menu text (conf_rom.sv), from rtl/confstr.txt with scripts/mkmenu.py
#   yc_sin.mif   the colour encoder's sine (yc_enc.sv), with scripts/mk_yc_sin.py
#   rtl/pinedra/own/ip/pll_core_one.v
#                Intel's PLL Reconfig core for one C counter a reconfiguration, made from the file
#                of the Quartus installation as the framework's ip/pll_one.sh makes it (the block
#                keeps a copy of all 18 counters; this reads the registers written last instead).
#                Intel's file and this copy of it stay out of the repository (NOTICE.md).

set rev [lindex $quartus(args) 2]
set stp [string match *_stp $rev]
post_message "pre_flow.tcl: revision $rev[expr {$stp ? { (the Debug page)} : {}}]"

proc python {args} {
    foreach exe {python python3 py} {
        if {![catch {exec $exe {*}$args} out]} { return $out }
        set err $out
    }
    post_message -type error "pre_flow.tcl: python $args: $err"
    qexit -error
}

set name [python scripts/mkmenu.py {*}[expr {$stp ? {--stp} : {}}] cfgstr.mif]
post_message "pre_flow.tcl: cfgstr.mif, the core is \"$name\""
python scripts/mk_yc_sin.py yc_sin.mif

set src [file join $quartus(quartus_rootpath) .. ip altera altera_pll_reconfig altera_pll_reconfig_core.v]
set f [open $src r]
set v [read $f]
close $f
set find {(= *)temp_c_cnt_(lo|hi|bypass_en|odd_duty_div_en) ?\[i\]}
set n [regsub -all $find $v {\1usr_c_cnt_\2} v]
if {$n != 10 || [regexp {= *temp_c_cnt} $v]} {
    post_message -type error "pre_flow.tcl: $n reads of the counters' copies in $src, not 10: another version of Intel's file"
    qexit -error
}
set f [open rtl/pinedra/own/ip/pll_core_one.v w]
fconfigure $f -translation lf
puts -nonewline $f $v
close $f
post_message "pre_flow.tcl: pll_core_one.v from $src"
