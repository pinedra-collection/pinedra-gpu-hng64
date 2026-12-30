# Timing constraints: Pinedra's framework (rtl/pinedra/own, from its fpga/own/Pinedra.sdc) and the core.
# Intel's own for the HPS are rtl/pinedra/own/ip/intel.sdc, read before this file.

# the board's three 50 MHz clocks
create_clock -name clk1_50 -period 20.000 [get_ports clk1_50]
create_clock -name clk2_50 -period 20.000 [get_ports clk2_50]
create_clock -name clk3_50 -period 20.000 [get_ports clk3_50]

# The PLLs' clocks. The framework's: 100 MHz (u_pll; its 25 and 200 MHz outputs drive nothing), the
# HDMI pixel clock as the PLL makes it before main has set a mode, 148.5 MHz (u_hpll), the audio
# clock (u_apll). The core's (u_hng|pll), VCO 1000 MHz: counter[0] clk3d (100), counter[1] clk1x
# (62.5), counter[2] clk2x (125), counter[3] the SDRAM clock (125 at 180 degrees), counter[4]
# clk_vid (50). clk1x, clk2x, the SDRAM clock and clk_vid rely on sharing it: clk2x is exactly twice
# clk1x (hng64_core.sv), and the display crosses from clk2x to clk_vid through registers only
# (hng64_vidcdc.sv).
derive_pll_clocks
derive_clock_uncertainty

# the SDRAM clock at its pin, through the DDIO output
create_generated_clock -name sdram_clk_pin -source [get_pins -compatibility_mode {*pll|pll_inst|altera_pll_i|cyclonev_pll|counter[3].output_counter|divclk}] [get_ports {sdram_clk}]

# Main sets the pixel clock for its mode, up to what the transmitter takes (165 MHz): the
# pixel clock's paths are asked for that much.
set_clock_uncertainty -setup -add -to [get_clocks {u_hpll|*}] 0.650

# Each of these is on its own: what crosses between them goes through flip-flops in a row, or
# is a value that stands still while it is taken (doc in each block's head; between the framework's
# clock and the core's, rtl/common/hng64_xdom.sv). clk3d is cut from the core's other clocks:
# everything between them crosses through hng64_3d's Gray-coded pointers, synchronisers and
# hng64_afifo (hng64_3d_bridge).
set_clock_groups -asynchronous \
    -group [get_clocks {u_pll|*}] \
    -group [get_clocks {u_hpll|*}] \
    -group [get_clocks {u_apll|*}] \
    -group [get_clocks {clk1_50}] \
    -group [get_clocks {clk2_50}] \
    -group [get_clocks {clk3_50}] \
    -group [get_clocks {*|fpga_interfaces|clocks_resets|h2f_user0_clk}] \
    -group [get_clocks {*|fpga_interfaces|peripheral_spim0|sclk_out}] \
    -group [get_clocks {*|fpga_interfaces|peripheral_i2c2|out_clk}] \
    -group [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[0]*}] \
    -group [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[1]* *|pll|pll_inst|*cyclonev_pll|counter[2]* *|pll|pll_inst|*cyclonev_pll|counter[3]* *|pll|pll_inst|*cyclonev_pll|counter[4]* sdram_clk_pin}]

# Main's word (the HPS's general-purpose output) is clocked by nothing the FPGA sees: its
# bits may arrive apart by less than a clock (main_link.sv), so their way to the first
# flip-flops is kept short and even.
set_net_delay -max 4.000 -from [get_pins -compatibility_mode {*|fpga_interfaces|h2f_gp|gp_out[*]}] -to [get_registers {*main_link:u_link|o1[*]}]

# core specific constraints

# The fitter works to a clk3d 0.3 ns shorter than the analyser reports. Seeds 2, 3 and 4 of 83ae5bf
# each ended 0.17 to 0.40 ns short on two or three paths of their own, with a total negative slack
# under 1.1 ns: the placer had counted the clock as all but met. And to a hold 0.25 ns longer: with
# 0.05, a3f3bc0 seed 3 and 4bf4d9b seed 4 were left 0.023 and 0.047 ns short of it at 100 C, each from
# a queue's write pointer into its MLAB in the next column (aed8092 seed 1, with none, by 0.012); with
# 0.15, 2c7dd87, 5af08cc and 5bacd53 seed 6 and 5910463 seed 3 by 0.003 to 0.059, each from a register
# into an MLAB's write address or data.
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set_clock_uncertainty -setup -add 0.3 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[0]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[0]*}]
    set_clock_uncertainty -hold -add 0.25 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[0]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[0]*}]
}

# And to a clk_vid 0.1 ns shorter: it was left 0.011 ns short in 70d2869 seed 5.
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set_clock_uncertainty -setup -add 0.1 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[4]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[4]*}]
}

# And to an HDMI clock 0.3 ns shorter: 3d68342 seed 5 ended 0.326 ns short on it at 100 C, the scaler's
# line memories (M10K column X49, rows 76 to 78) into its multipliers' input registers in DSP blocks
# 48 rows away (X54, rows 28 and 30), a 5.3 ns route; four endpoints.
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set_clock_uncertainty -setup -add 0.3 -from [get_clocks {u_hpll|*}] -to [get_clocks {u_hpll|*}]
}

# And to a hold 0.4 ns longer between clk1x and clk2x. The two share edges and have a clock tree each.
# The fitter left one such path short of its hold at 100 C in fb848bf seed 3 (0.220 ns, the host's
# scr_size into the ROM cache) and in a66c1b8 seed 3 (0.338 ns, the host's DDR3 write data into the
# arbiter: two registers in one block, the clocks 0.875 ns apart there, the data 0.607 ns).
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set_clock_uncertainty -hold -add 0.4 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[1]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[2]*}]
    set_clock_uncertainty -hold -add 0.4 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[2]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[1]*}]
}

# And to a clk1x hold 0.15 ns longer: 76189a4 seed 4 was left 0.065 ns short of it at 100 C, the ARM
# host's data queue's write pointer into its MLAB, as clk3d's queues were.
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set_clock_uncertainty -hold -add 0.15 -from [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[1]*}] -to [get_clocks {*|pll|pll_inst|*cyclonev_pll|counter[1]*}]
}

# And to 0.4 ns of data delay more than the hold asks at an MLAB's write data and address registers. The
# margins above did not stop these: 76189a4 and 8f02879 seed 5 ended 0.007 and 0.043 ns short at 100 C
# with clk3d's at 0.25. In 8f02879 seed 5 every such path under +0.2 ends in the MLAB column X25, where
# the clock is 0.66 ns later than at the register that drives it (0.38 or less into the other columns);
# the fitter had lengthened eight of the nine to 0.80 ns or more and left the ninth at 0.62. The fitter
# gives more than is asked: clk3d's smallest hold at these registers was 1.25, 1.22 and 0.92 ns in
# c8d05a1 seeds 3, 4 and 5, where 8f02879's were 0.33, 0.31 and -0.043, and it added 4,030 ns of clk3d
# routing for hold where it had added 2,190 (seed 4). Seeds 3 and 4 missed clk3d's setup, by 0.232 and
# 0.001 ns, which 8f02879's had met. A smaller value has not been built.
if {$::quartus(nameofexecutable) ne "quartus_sta"} {
    set mlab_wr [get_registers -nowarn {*|lutrama*~OBSERVABLEPORTA*}]
    post_message -type info "HyperNG64.sdc: [get_collection_size $mlab_wr] MLAB write registers given a minimum delay"
    if {[get_collection_size $mlab_wr] > 0} {
        set_min_delay 0.4 -to $mlab_wr
    } else {
        post_message -type critical_warning "HyperNG64.sdc: no MLAB write registers matched -- their minimum delay NOT applied"
    }
}

# clk1x and clk_vid: nothing passes between them. The pixels, and the picture's mode with them, cross from clk2x
# (hng64_vidcdc.sv) and are timed.

# SDRAM: the daughterboard's chip, clocked by counter[3] through a DDIO output to the sdram_clk pin (its clock is made above). The
# chip numbers are the MS32 and Seta cores', from Psikyo (CL2; which part they are for is not recorded).
# Reads do not close at 125 MHz, and no capture phase would: docs/HACKS.md.
set sdram_tAC   6.0    ;# memory CLK -> data valid, max
set sdram_tOH   2.7    ;# memory CLK -> data hold, min
set sdram_tDS   1.5    ;# memory input setup
set sdram_tDH   0.8    ;# memory input hold
set sdram_board 0.5    ;# trace + pin, max, each direction
set sdram_board_min 0.1
# read data crosses the board twice: the clock out to the chip, the data back
set_input_delay -clock sdram_clk_pin -max [expr {$sdram_tAC + 2 * $sdram_board}]     [get_ports {sdram_dq[*]}]
set_input_delay -clock sdram_clk_pin -min [expr {$sdram_tOH + 2 * $sdram_board_min}] [get_ports {sdram_dq[*]}]
# dq_in: rtl/memory/sdram/sdram.sv captures the bus there, every cycle, in the I/O cell, on the clk2x edge
# 12 ns after the chip edge that drives the data (the READ reaches the pins a clock after cmd_q; CL2;
# dq_in, dq_in2, then the lane at STATE_READ0). No hold multicycle: a burst changes the data every
# clock, so the hold check belongs on the edge before that one, the default.
set sdram_dq_regs [get_registers {*sdram:u_sdram|dq_in[*]}]
if {[get_collection_size $sdram_dq_regs] > 0} {
    set_multicycle_path -setup 2 -from [get_clocks {sdram_clk_pin}] -to $sdram_dq_regs
} else {
    post_message -type critical_warning "HyperNG64.sdc: no sdram dq_in registers matched -- SDRAM read multicycle NOT applied"
}
set sdram_outs [get_ports {sdram_a[*] sdram_ba[*] sdram_dq[*] sdram_dqml sdram_dqmh sdram_ras_n sdram_cas_n sdram_we_n sdram_cs_n sdram_cke}]
set_output_delay -clock sdram_clk_pin -max [expr {$sdram_tDS + $sdram_board}]      $sdram_outs
set_output_delay -clock sdram_clk_pin -min [expr {-$sdram_tDH + $sdram_board_min}] $sdram_outs
