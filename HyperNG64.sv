// SPDX-License-Identifier: GPL-3.0-or-later
//
// HyperNG64 for MiSTer, the video and 3D half (README.md), in Pinedra's own framework
// (rtl/pinedra/own/pinedra_top.sv, which has this module where the framework has its core): the
// core's clocks, the ring reader (rtl/host/arm_host.sv), rtl/hng64_core.sv and the analog picture's
// crossing. The board's CPUs, I/O and sound are a program on the ARM.
//
// CLOCKS. The core's own PLL, as before: clk3d the 3D, clk1x the ARM's writes and the ring reader,
// clk2x SDRAM, DDR3 and video, clk_vid (50 MHz) the analog picture. The framework's clock `clk`
// (100 MHz, its own PLL) has nothing to do with them: the keys, pads, mouse and options come from it
// and the menu's requests go to it through rtl/common/hng64_xdom.sv.
//
// MEMORY. The core has the HPS's memory port 1, on clk2x (clk_mem); the framework's guard stands
// between (mem_guard.sv) and holds mem_rst while the port may not be used, which is this module's
// power-up reset beside the PLL's lock. The OSD's Reset is arm_host's `restart`, as before.
//
// HDMI shows a framebuffer in DDR3, which hng64_fbout writes (docs/HOST_PORT.md, "The picture for
// HDMI"). Until a frame is there, and whenever the board is in reset, it is the loading picture the
// ARM side puts at 0x30000000 (640 x 480). rtl/host/hng64_fbsel.sv says which buffer.
//
// The analog picture leaves on clk_vid with a pixel wherever vid_ce is 1 (one clock in two at
// 31 kHz, in four at 15 kHz); the framework's overlay, colour encoder and pins follow on that clock.

module hng64_top
(
	input  wire         clk_50,

	// ---- the framework's side, on its clock ----
	input  wire         clk,
	input  wire  [10:0] key,              // [10] toggles per event
	input  wire  [24:0] mouse,            // [24] toggles per packet
	input  wire  [15:0] mouse_ext,
	input  wire  [31:0] pad,
	input  wire  [15:0] stick_l, stick_r,
	input  wire  [36:0] pad_ev,           // [36] toggles per event
	input  wire [127:0] opt,
	input  wire         direct_video,
	input  wire         force_31k,        // MiSTer.ini's forced scan doubler
	output reg   [15:0] osd_hide,
	output reg          opt_set,          // a clock's pulse, with opt_new
	output reg   [63:0] opt_new,
	output wire         str_we,           // a character of a program's OSD lines
	output wire   [9:0] str_wa,
	output wire   [7:0] str_wd,

	input  wire         hdmi_vbl,         // any clock
	output wire  [31:0] fb_base,
	output wire  [11:0] fb_w, fb_h,
	output wire  [13:0] fb_stride,
	output wire         pic_fill,         // no ratio for the picture: it fills the screen
	output wire         hdmi_wait,        // hold HDMI's front porch: no new frame yet

	// ---- memory port 1, on clk_mem ----
	output wire         clk_mem,
	output wire         mem_por,          // the core's PLL is not locked
	input  wire         mem_rst,          // the guard holds the port's user in reset
	input  wire         DDRAM_BUSY,
	output wire   [7:0] DDRAM_BURSTCNT,
	output wire  [28:0] DDRAM_ADDR,
	input  wire  [63:0] DDRAM_DOUT,
	input  wire         DDRAM_DOUT_READY,
	output wire         DDRAM_RD,
	output wire  [63:0] DDRAM_DIN,
	output wire   [7:0] DDRAM_BE,
	output wire         DDRAM_WE,

	// ---- the analog picture, on clk_vid; positive syncs ----
	output wire         clk_vid,
	output wire         vid_ce,
	output wire   [7:0] vid_r, vid_g, vid_b,
	output wire         vid_hs, vid_vs, vid_de,
	output wire         vid_f1,           // the field of the lower lines
	output reg          vid_15k,
	output reg          vid_retimed,      // a clock's pulse: the lines' or fields' length has changed

	output wire  [12:0] SDRAM_A,
	inout  wire  [15:0] SDRAM_DQ,
	output wire         SDRAM_DQML, SDRAM_DQMH,
	output wire   [1:0] SDRAM_BA,
	output wire         SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS, SDRAM_CLK, SDRAM_CKE,

	output wire         led               // a line's pass started late
);

// The Debug page (H2) is in the menu of the stp revision only, which defines DEBUG_ISSP; its bits
// still work from a .CFG in the release. Every switch is worded so that 0 is normal.
`ifdef DEBUG_ISSP
localparam DEBUG_MENU_HIDE = 1'b0;
`else
localparam DEBUG_MENU_HIDE = 1'b1;
`endif

///////////////////////   CLOCKS   ///////////////////////////////

// The PLL is generated reconfigurable, and nothing reconfigures it: its reconfiguration
// block is held as altera_pll.v holds a PLL generated without one (mdiodis, rstn and
// sershiftload high: bits 29, 1 and 28), which keeps the counters, and their names in the SDC.
localparam [63:0] PLL_IDLE = 64'h0000_0000_3000_0002;

wire clk3d, clk1x, clk2x, clk_sdram, pll_locked;
pll pll
(
	.refclk(clk_50),
	.rst(1'b0),
	.outclk_0(clk3d),
	.outclk_1(clk1x),
	.outclk_2(clk2x),
	.outclk_3(clk_sdram),
	.outclk_4(clk_vid),
	.locked(pll_locked),
	.reconfig_to_pll(PLL_IDLE),
	.reconfig_from_pll()
);

// SDRAM_CLK through a DDIO output, so it leaves from the I/O cell as the data does: as a plain
// assign the PLL output reached the pin through fabric routing and the read capture missed clk2x
// by 2.4 ns. datain_h 1, datain_l 0: the pin follows clk_sdram, whose phase stays the PLL's.
altddio_out
#(
	.extend_oe_disable("OFF"),
	.intended_device_family("Cyclone V"),
	.invert_output("OFF"),
	.lpm_hint("UNUSED"),
	.lpm_type("altddio_out"),
	.oe_reg("UNREGISTERED"),
	.power_up_high("OFF"),
	.width(1)
)
sdramclk_ddr
(
	.datain_h(1'b1),
	.datain_l(1'b0),
	.outclock(clk_sdram),
	.dataout(SDRAM_CLK),
	.aclr(1'b0),
	.aset(1'b0),
	.oe(1'b1),
	.outclocken(1'b1),
	.sclr(1'b0),
	.sset(1'b0)
);

assign clk_mem = clk2x;
assign mem_por = ~pll_locked;

// the power-up reset: the PLL not locked, or the memory port not to be used. The guard holds its
// reset 16 clocks longer than the port is closed; this is there after one clock, and after one of
// clk1x more for the ring reader.
reg  por = 1'b1, por1 = 1'b1;
always @(posedge clk2x or negedge pll_locked)
	if (!pll_locked) por <= 1'b1;
	else             por <= mem_rst;
always @(posedge clk1x or negedge pll_locked)
	if (!pll_locked) por1 <= 1'b1;
	else             por1 <= por;
// Only the first of these resets finds the ARM's OSD words (0x60, 0x68) an earlier core's: after the
// reset button or main's reset they are the running program's.
reg  loaded = 1'b0;
always @(posedge clk1x or negedge pll_locked)
	if (!pll_locked) loaded <= 1'b0;
	else if (!por1)  loaded <= 1'b1;

///////////////////////   FROM THE FRAMEWORK   ////////////////////

// the options, keys, mouse and pads, into clk1x (the event bundles change only with their toggles)
wire [127:0] status;
wire         sc31;
wire  [10:0] ps2_key;
wire  [24:0] ps2_mouse;
wire  [15:0] ps2_mouse_ext, joy_l, joy_r;
wire  [31:0] joy;
wire  [36:0] pad_ev_q;
hng64_xbus #(.W(129)) u_x_opt   (.s_clk(clk), .s_d({force_31k, opt}), .d_clk(clk1x), .d_hold(1'b0), .d_q({sc31, status}), .d_new());
hng64_xbus #(.W(11))  u_x_key   (.s_clk(clk), .s_d(key), .d_clk(clk1x), .d_hold(1'b0), .d_q(ps2_key), .d_new());
hng64_xbus #(.W(41))  u_x_mouse (.s_clk(clk), .s_d({mouse_ext, mouse}), .d_clk(clk1x), .d_hold(1'b0),
                                 .d_q({ps2_mouse_ext, ps2_mouse}), .d_new());
hng64_xbus #(.W(64))  u_x_pad   (.s_clk(clk), .s_d({stick_r, stick_l, pad}), .d_clk(clk1x), .d_hold(1'b0),
                                 .d_q({joy_r, joy_l, joy}), .d_new());
hng64_xbus #(.W(37))  u_x_padev (.s_clk(clk), .s_d(pad_ev), .d_clk(clk1x), .d_hold(1'b0), .d_q(pad_ev_q), .d_new());

// the menu's lines hidden: the ARM's (bits 0 and 1 are Pinedra's daemon's), and the core's own:
// 2 the Debug page, 5 what HDMI alone has
wire [15:0] a_hide, x_hide;
hng64_xbus #(.W(16)) u_x_hide (.s_clk(clk1x), .s_d(a_hide), .d_clk(clk), .d_hold(1'b0), .d_q(x_hide), .d_new());
always @(posedge clk) osd_hide <= x_hide | {10'd0, direct_video, 2'b00, DEBUG_MENU_HIDE, 2'b00};

// the ARM's request for the options' low 16 bits (0x68): the rest of the word as it stands
wire        a_oset, x_onew;
wire [15:0] a_onew, x_oval;
reg         os_t = 1'b0;
reg  [15:0] os_d = 16'd0;
always @(posedge clk1x) if (a_oset) begin os_t <= ~os_t; os_d <= a_onew; end
wire        x_ot;
hng64_xbus #(.W(17)) u_x_oset (.s_clk(clk1x), .s_d({os_t, os_d}), .d_clk(clk), .d_hold(1'b0), .d_q({x_ot, x_oval}), .d_new(x_onew));
always @(posedge clk) begin
	opt_set <= x_onew;
	opt_new <= {opt[63:16], x_oval};
end

// a program's OSD lines
wire        a_swe;
wire  [9:0] a_swa;
wire  [7:0] a_swd;
hng64_xstream #(.W(18)) u_x_str (.s_clk(clk1x), .s_we(a_swe), .s_d({a_swa, a_swd}), .d_clk(clk), .d_we(str_we), .d_q({str_wa, str_wd}));

// the analog picture, as Pinedra's Video page has it: 31 kHz or 15, Auto being 15 unless MiSTer.ini forces the
// scan doubler; at 15 kHz interlaced (Auto too) or progressive
reg         ilace = 1'b1, prog = 1'b0;
always @(posedge clk1x) begin
	ilace <= ~(status[2:1] == 2'd1 || (status[2:1] != 2'd2 && sc31));
	prog  <= status[4:3] == 2'd2;
end
wire  [4:0] pos_h, pos_v;
wire  [1:0] pos_mix;

///////////////////////   THE ARM'S COMMANDS   ////////////////////

wire        hw_valid, hw_ready, ev_valid, ev_ready, ev_vblank, ev_clear;
wire  [3:0] hw_sel, hw_be;
wire [21:0] hw_addr;
wire [31:0] hw_wdata;
wire [15:0] ev_frame;
wire  [8:0] ev_line;

// The ring reader holds the board in reset from power-up, across a new session and across the
// OSD's reset, until the arbiter has no read outstanding.
wire        brd_rst, m_read, m_write, m_waitn, m_rvalid;
wire [31:0] m_addr, m_wdata, m_wdata_hi, m_rdata, m_rdata_hi;
wire [10:0] m_burst;
wire  [3:0] m_be, m_be_hi;
wire [63:0] st_frames;
wire [63:0] st_late;
wire [15:0] vid_frame;
wire  [7:0] dbg_ddr_inflight;
reg         ddr_idle;
always @(posedge clk1x) ddr_idle <= dbg_ddr_inflight == 8'd0;
// for 0x40: clocks of clk2x a request waited for the memory port, and the lines of HDMI's picture not written
reg         dd_wait = 1'b0;
reg  [31:0] dd_n = 32'd0;
wire [15:0] fb_drop;
reg  [47:0] st_mem = 48'd0;
always @(posedge clk2x) begin
	dd_wait <= (DDRAM_RD || DDRAM_WE) && DDRAM_BUSY;
	if (por)          dd_n <= 32'd0;
	else if (dd_wait) dd_n <= dd_n + 32'd1;
end
always @(posedge clk1x) st_mem <= {fb_drop, dd_n};
// the buffer HDMI took last
wire  [1:0] fb_pub, fb_scan;
wire        fb_live;
reg  [31:0] disp_base = 32'h3000_0000;
always @(posedge clk1x) disp_base <= fb_live ? {8'h3F, 4'h4 + {2'b00, fb_scan}, 20'd0} : 32'h3000_0000;
wire [23:0] a_wait;

arm_host u_arm
(
	.clk(clk1x), .rst(por1), .restart(status[0]), .warm(loaded),
	.brd_rst(brd_rst), .brd_idle(ddr_idle),
	.m_read(m_read), .m_write(m_write), .m_addr(m_addr), .m_burst(m_burst), .m_be(m_be),
	.m_be_hi(m_be_hi), .m_wdata(m_wdata), .m_wdata_hi(m_wdata_hi), .m_waitn(m_waitn),
	.m_rvalid(m_rvalid), .m_rdata(m_rdata), .m_rdata_hi(m_rdata_hi),
	.hw_valid(hw_valid), .hw_ready(hw_ready), .hw_sel(hw_sel), .hw_addr(hw_addr), .hw_be(hw_be),
	.hw_wdata(hw_wdata),
	.ev_valid(ev_valid), .ev_ready(ev_ready), .ev_vblank(ev_vblank), .ev_clear(ev_clear),
	.ev_frame(ev_frame), .ev_line(ev_line),
	.st_frames(st_frames), .st_late(st_late), .vid_frame(vid_frame),
	.st_mem({16'd0, st_mem}), .disp_base(disp_base),
	.pos_h(pos_h), .pos_v(pos_v), .pos_mix(pos_mix), .wait_max(a_wait),
	.ps2_key(ps2_key), .ps2_mouse(ps2_mouse), .ps2_mouse_ext(ps2_mouse_ext),
	.joy0(joy), .joy0_l(joy_l), .joy0_r(joy_r), .pad_ev(pad_ev_q),
	.status(status[63:0]), .osd_hide(a_hide), .opt_set(a_oset), .opt_new(a_onew),
	.str_we(a_swe), .str_wa(a_swa), .str_wd(a_swd)
);

///////////////////////   BOARD   /////////////////////////////////

wire       ce_pix, hsync, vsync, hblank, vblank, core_f1, core_15k, core_rt;
wire [7:0] r, g, b;
wire        board_reset, dbg_late;
wire [11:0] dbg_3d;
wire        dbg_3d_tri, dbg_3d_up;
wire [31:0] dbg_vid;
wire [48:0] dbg_spr;
wire [185:0] dbg_tq;
wire  [59:0] dbg_sc;
wire [154:0] dbg_rc;

hng64_core u_core
(
	.clk1x(clk1x), .clk2x(clk2x), .clk3d(clk3d), .por(por), .reset(brd_rst),

	.hw_valid(hw_valid), .hw_ready(hw_ready), .hw_sel(hw_sel), .hw_addr(hw_addr), .hw_be(hw_be),
	.hw_wdata(hw_wdata),
	.ev_valid(ev_valid), .ev_ready(ev_ready), .ev_vblank(ev_vblank), .ev_clear(ev_clear),
	.ev_frame(ev_frame), .ev_line(ev_line),
	.st_frames(st_frames), .st_late(st_late), .vid_frame(vid_frame), .board_reset(board_reset),
	.m_read(m_read), .m_write(m_write), .m_addr(m_addr), .m_burst(m_burst), .m_be(m_be),
	.m_be_hi(m_be_hi), .m_wdata(m_wdata), .m_wdata_hi(m_wdata_hi), .m_waitn(m_waitn),
	.m_rvalid(m_rvalid), .m_rdata(m_rdata), .m_rdata_hi(m_rdata_hi),
	.fb_pub(fb_pub), .fb_pub_t(), .fb_live(fb_live), .fb_scan(fb_scan), .fb_drop(fb_drop),
	.flip(status[65]),
	.ilace(ilace), .prog(prog), .pos_h(pos_h), .pos_v(pos_v), .mix(pos_mix),
	.border(status[77]),

	.SDRAM_A(SDRAM_A), .SDRAM_DQ(SDRAM_DQ), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
	.SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE),
	.SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(), .SDRAM_CKE(SDRAM_CKE),

	.DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE),

	.ce_pix(ce_pix), .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .f1(core_f1),
	.slow(core_15k), .retimed(core_rt),
	.r(r), .g(g), .b(b),
	.dbg_layer_off(status[86:81]), .dbg_late(dbg_late), .dbg_ddr_inflight(dbg_ddr_inflight),
	.dbg_3d(dbg_3d), .dbg_3d_tri(dbg_3d_tri), .dbg_3d_up(dbg_3d_up),
	.dbg_vid(dbg_vid), .dbg_spr(dbg_spr), .dbg_tq(dbg_tq), .dbg_sc(dbg_sc), .dbg_rc(dbg_rc)
);

///////////////////////   HDMI'S PICTURE   ////////////////////////

// rtl/host/hng64_fbsel.sv: the buffer it shows, and its wait for the game's next frame
wire       x_live;
wire [1:0] x_pub;
hng64_xbus #(.W(3)) u_x_fb (.s_clk(clk2x), .s_d({fb_live, fb_pub}), .d_clk(clk), .d_hold(1'b0), .d_q({x_live, x_pub}), .d_new());

wire [23:0] x_wait;
hng64_xbus #(.W(24)) u_x_wait (.s_clk(clk1x), .s_d(a_wait), .d_clk(clk), .d_hold(1'b0), .d_q(x_wait), .d_new());
wire [1:0] scan;
hng64_fbsel u_fbsel
(
	.clk(clk), .vbl(hdmi_vbl), .live(x_live), .pub(x_pub),
	.crop(opt[77] ? 2'd0 : opt[70:69]),   // a crop would take the light gun's border off
	 .crop_ofs(opt[75:71]), .fill(opt[7]), .wait_max(x_wait),
	.fb_base(fb_base), .fb_w(fb_w), .fb_h(fb_h), .fb_stride(fb_stride), .pic_fill(pic_fill),
	.scan(scan), .hdmi_wait(hdmi_wait)
);
hng64_xbus #(.W(2), .INIT(2'd2)) u_x_scan (.s_clk(clk), .s_d(scan), .d_clk(clk2x), .d_hold(1'b0), .d_q(fb_scan), .d_new());

///////////////////////   DEBUG PROBE   ///////////////////////////

`ifdef DEBUG_ISSP
// ISSP instance F: whether frames come out, the ARM's commands arrive and the 3D runs. Counters have
// no reset (they count from configuration), saturate, and clear on source bit 0. Field table:
// scripts/read_issp.tcl, fields_F; keep the two in step.
//
//   [15:0]    vblanks (vid_frame)              [31:16]   display-list uploads
//   [47:32]   triangles to the rasteriser      [59:48]   dbg_3d: {dl_upbusy, dl_busy, state[3:0],
//                                                          queued[5:0]} (hng64_3d)
//   [67:60]   DDR3 reads in flight             [68]      PLL locked
//   [69]      the board in reset               [70]      a line's pass started late
//   [71]      a write waits                    [87:72]   writes taken
//   [151:88]  st_frames (hng64_host)           [183:152] st_late[31:0]
wire [7:0] src_f;
wire       dbg_clear = src_f[0];

reg [15:0] cnt_up = 0, cnt_tri = 0, cnt_hw = 0;
always @(posedge clk1x) begin
	if (dbg_clear) begin
		cnt_up <= 0;
		cnt_hw <= 0;
	end else begin
		if (dbg_3d_up && ~&cnt_up)              cnt_up <= cnt_up + 1'd1;
		if (hw_valid && hw_ready && ~&cnt_hw)   cnt_hw <= cnt_hw + 1'd1;
	end
end
always @(posedge clk3d) begin
	if (dbg_clear)                      cnt_tri <= 0;
	else if (dbg_3d_tri && ~&cnt_tri)   cnt_tri <= cnt_tri + 1'd1;
end

issp_probe #(.INSTANCE_ID("F"), .PROBE_W(184), .SOURCE_W(8)) u_issp_f (
	.clk(clk1x),
	.probe({st_late[31:0], st_frames, cnt_hw, hw_valid && !hw_ready, dbg_late, board_reset, pll_locked,
	        dbg_ddr_inflight, dbg_3d, cnt_tri, cnt_up, vid_frame}),
	.source(src_f)
);

// ISSP instance V (clk2x): the video's scheduling and the DDR3 arbiter's requests. Field table:
// read_issp.tcl fields_V. Counters saturate and are cleared by F's source bit 0.
//   [31:0]    dbg_vid (hng64_core), sampled    [47:32]   frame_starts
//   [63:48]   line_starts                      [79:64]   late passes
//   [95:80]   late passes in the last frame    [104:96]  line_starts before its first late pass
//   the last frame's longest line pass, in clk2x clocks (a line is 3840):
//   [120:105] its length (linepass busy)       [136:121] sprites busy in it
//   [152:137] a tilemap busy                   [168:153] 3D fetch busy
//   [184:169] mixer busy                       [200:185] a video DDR3 read (0, 1, 5) not taken
//   [216:201] a 3D write offered
//   [265:217] the sprite engine, sampled (hng64_sprite dbg_q)
reg [31:0] vid_s;
reg [15:0] cnt_fs = 0, cnt_ls = 0, cnt_late = 0, late_cur = 0, late_last = 0;
reg  [8:0] ls_cur = 0, first_cur = 0, first_last = 0;
always @(posedge clk2x) begin
	vid_s <= dbg_vid;
	if (dbg_clear) begin
		cnt_fs <= 0; cnt_ls <= 0; cnt_late <= 0;
	end else begin
		if (dbg_vid[0] && ~&cnt_fs)   cnt_fs   <= cnt_fs + 1'd1;
		if (dbg_vid[1] && ~&cnt_ls)   cnt_ls   <= cnt_ls + 1'd1;
		if (dbg_vid[13] && ~&cnt_late) cnt_late <= cnt_late + 1'd1;
	end
	if (dbg_vid[0]) begin
		late_last  <= late_cur;   late_cur  <= 0;
		first_last <= first_cur;  first_cur <= 9'h1FF;
		ls_cur     <= 0;
	end else begin
		if (dbg_vid[1] && ~&ls_cur) ls_cur <= ls_cur + 1'd1;
		if (dbg_vid[13]) begin
			if (~&late_cur) late_cur <= late_cur + 1'd1;
			if (late_cur == 0) first_cur <= ls_cur;
		end
	end
end
// per pass: counted while the line pass is busy, the longest kept for the frame
reg [15:0] p_len, p_spr, p_tm, p_f3, p_mix, p_stall, p_wv;
reg [15:0] m_len, m_spr, m_tm, m_f3, m_mix, m_stall, m_wv;
reg [15:0] l_len, l_spr, l_tm, l_f3, l_mix, l_stall, l_wv;
reg        pass_q;
wire       pass_on  = vid_s[10];
wire       vstall   = |(vid_s[21:14] & ~vid_s[29:22] & 8'b0010_0011);
function [15:0] inc(input [15:0] v, input c); inc = (c && ~&v) ? v + 1'd1 : v; endfunction
always @(posedge clk2x) begin
	pass_q <= pass_on;
	if (pass_on && !pass_q) begin
		p_len <= 1; p_spr <= vid_s[9]; p_tm <= |vid_s[7:4]; p_f3 <= vid_s[8];
		p_mix <= vid_s[3]; p_stall <= vstall; p_wv <= vid_s[30];
	end else if (pass_on) begin
		p_len <= inc(p_len, 1'b1); p_spr <= inc(p_spr, vid_s[9]); p_tm <= inc(p_tm, |vid_s[7:4]);
		p_f3 <= inc(p_f3, vid_s[8]); p_mix <= inc(p_mix, vid_s[3]); p_stall <= inc(p_stall, vstall);
		p_wv <= inc(p_wv, vid_s[30]);
	end else if (pass_q && p_len > m_len) begin
		{m_len, m_spr, m_tm, m_f3, m_mix, m_stall, m_wv} <= {p_len, p_spr, p_tm, p_f3, p_mix, p_stall, p_wv};
	end
	if (vid_s[0]) begin
		{l_len, l_spr, l_tm, l_f3, l_mix, l_stall, l_wv} <= {m_len, m_spr, m_tm, m_f3, m_mix, m_stall, m_wv};
		m_len <= 0;
	end
end

reg [48:0] spr_s;
always @(posedge clk2x) spr_s <= dbg_spr;
issp_probe #(.INSTANCE_ID("V"), .PROBE_W(266), .SOURCE_W(1)) u_issp_v (
	.clk(clk2x),
	.probe({spr_s, l_wv, l_stall, l_mix, l_f3, l_tm, l_spr, l_len, first_last, late_last, cnt_late, cnt_ls, cnt_fs, vid_s}),
	.source()
);

// ISSP instance Q: the tilemap engines' stages and queues and the arbiters' reply tags
// (hng64_video dbg_tq), for a pass that never ends: which reply is owed, VRAM or tile ROM.
reg [185:0] tq_s;
always @(posedge clk2x) tq_s <= dbg_tq;
issp_probe #(.INSTANCE_ID("Q"), .PROBE_W(186), .SOURCE_W(1)) u_issp_q (
	.clk(clk2x),
	.probe(tq_s),
	.source()
);

// ISSP instance S: sprite pixels in the last frame - drawn, past the z-test, read by the mixer
reg [59:0] sc_s;
always @(posedge clk2x) sc_s <= dbg_sc;
issp_probe #(.INSTANCE_ID("S"), .PROBE_W(60), .SOURCE_W(1)) u_issp_s (
	.clk(clk2x),
	.probe(sc_s),
	.source()
);

// ISSP instance D: the DDR3 port over the last frame, latched at each vblank rise (clk2x): clocks
// with a request presented, clocks of those it waited on DDRAM_BUSY, reads and writes it took, and
// the sum of reads in flight each clock, so the mean read latency is that sum over the reads
// (Little's law). Field table: read_issp.tcl fields_D.
reg [21:0] dd_req = 0, dd_stall = 0, dd_rd = 0, dd_wr = 0, ld_req = 0, ld_stall = 0, ld_rd = 0, ld_wr = 0;
reg [31:0] dd_infl = 0, ld_infl = 0;
reg  [7:0] dd_frames = 0;
reg        dd_vb = 0;
wire       dd_any = DDRAM_RD || DDRAM_WE;
always @(posedge clk2x) begin
	dd_vb <= vblank;
	if (vblank && !dd_vb) begin
		ld_req    <= dd_req;
		ld_stall  <= dd_stall;
		ld_rd     <= dd_rd;
		ld_wr     <= dd_wr;
		ld_infl   <= dd_infl;
		dd_frames <= dd_frames + 1'd1;
		dd_req    <= 0;
		dd_stall  <= 0;
		dd_rd     <= 0;
		dd_wr     <= 0;
		dd_infl   <= 0;
	end else begin
		dd_req   <= dd_req + dd_any;
		dd_stall <= dd_stall + (dd_any && DDRAM_BUSY);
		dd_rd    <= dd_rd + (DDRAM_RD && !DDRAM_BUSY);
		dd_wr    <= dd_wr + (DDRAM_WE && !DDRAM_BUSY);
		dd_infl  <= dd_infl + dbg_ddr_inflight;
	end
end
issp_probe #(.INSTANCE_ID("D"), .PROBE_W(128), .SOURCE_W(1)) u_issp_d (
	.clk(clk2x),
	.probe({dd_frames, ld_infl, ld_wr, ld_rd, ld_stall, ld_req}),
	.source()
);

// ISSP instance E: where the 3D's time goes, over the last video frame (clk2x clocks, latched at each
// vblank rise): its sequence state (hng64_3d st, sampled across from clk3d) running the engine,
// flushing, finishing, waiting for the display to take a plane, idle with nothing queued; clocks
// with an upload having to wait; and clk3d clocks over the frame (a clk3d count crossed in Gray code),
// to check the 3D's clock. Field table: read_issp.tcl fields_E.
wire [3:0] e3_st = dbg_3d[9:6];
reg [20:0] e3_runw = 0, e3_flush = 0, e3_fin = 0, e3_swap = 0, e3_idle = 0, e3_full = 0;
reg [20:0] l3_runw = 0, l3_flush = 0, l3_fin = 0, l3_swap = 0, l3_idle = 0, l3_full = 0;
reg [20:0] c3_bin = 0, c3_gray = 0;
reg [20:0] c3_s1 = 0, c3_s2 = 0, c3_at = 0, l3_c3 = 0;
reg        e3_vb = 0;
always @(posedge clk3d) begin
	c3_bin  <= c3_bin + 1'd1;
	c3_gray <= (c3_bin + 1'd1) ^ ((c3_bin + 1'd1) >> 1);
end
function [20:0] ungray21(input [20:0] g);
	integer k;
	begin
		ungray21[20] = g[20];
		for (k = 19; k >= 0; k = k - 1) ungray21[k] = ungray21[k + 1] ^ g[k];
	end
endfunction
always @(posedge clk2x) begin
	c3_s1 <= c3_gray;
	c3_s2 <= c3_s1;
	e3_vb <= vblank;
	if (vblank && !e3_vb) begin
		l3_runw <= e3_runw; l3_flush <= e3_flush; l3_fin <= e3_fin;
		l3_swap <= e3_swap; l3_idle <= e3_idle; l3_full <= e3_full;
		l3_c3   <= ungray21(c3_s2) - c3_at;
		c3_at   <= ungray21(c3_s2);
		e3_runw <= 0; e3_flush <= 0; e3_fin <= 0; e3_swap <= 0; e3_idle <= 0; e3_full <= 0;
	end else begin
		e3_runw  <= e3_runw  + (e3_st == 4'd4);
		e3_flush <= e3_flush + (e3_st == 4'd9);
		e3_fin   <= e3_fin   + (e3_st == 4'd10);
		e3_swap  <= e3_swap  + (e3_st == 4'd11);
		e3_idle  <= e3_idle  + (e3_st == 4'd6 && dbg_3d[5:0] == 6'd0);
		e3_full  <= e3_full  + dbg_3d[11];
	end
end
issp_probe #(.INSTANCE_ID("E"), .PROBE_W(147), .SOURCE_W(1)) u_issp_e (
	.clk(clk2x),
	.probe({l3_c3, l3_full, l3_idle, l3_swap, l3_fin, l3_flush, l3_runw}),
	.source()
);

// ISSP instance R: one line of the sprite engine's traffic. Source {arm toggle, line, sel, idx}:
// a toggle arms a capture of the next pass for `line`: every ROM read the port takes (address),
// every reply word, and every line-buffer write (both pixels). sel 0/1/2 with idx reads them back.
wire [19:0] src_r;
reg   [1:0] r_arm_s = 0;
reg         r_armed = 0, r_on = 0, r_seen = 0;
reg   [6:0] r_nreq = 0, r_nrep = 0;
reg   [7:0] r_npix = 0;
reg  [25:0] r_req [0:127];
reg  [63:0] r_rep [0:127];
reg  [51:0] r_pix [0:255];
reg  [63:0] r_q;
wire  [8:0] rc_line  = dbg_rc[154:146];
wire        rc_start = dbg_rc[145];
wire [31:0] rc_px    = dbg_rc[144:113];
wire [17:0] rc_x     = dbg_rc[112:95];
wire  [1:0] rc_we    = dbg_rc[94:93];
wire [63:0] rc_rep   = dbg_rc[92:29];
wire        rc_valid = dbg_rc[28], rc_ready = dbg_rc[27], rc_rd = dbg_rc[26];
wire [25:0] rc_addr  = dbg_rc[25:0];
always @(posedge clk2x) begin
	r_arm_s <= {r_arm_s[0], src_r[19]};
	if (r_arm_s[1] != r_seen) begin
		r_seen  <= r_arm_s[1];
		r_armed <= 1'b1;
	end
	if (rc_start) begin
		if (r_armed && rc_line == src_r[18:10]) begin
			r_on <= 1'b1; r_armed <= 1'b0;
			r_nreq <= 0; r_nrep <= 0; r_npix <= 0;
		end else r_on <= 1'b0;
	end else if (r_on) begin
		if (rc_rd && rc_ready && ~&r_nreq) begin r_req[r_nreq] <= rc_addr; r_nreq <= r_nreq + 1'd1; end
		if (rc_valid && ~&r_nrep)          begin r_rep[r_nrep] <= rc_rep;  r_nrep <= r_nrep + 1'd1; end
		if (|rc_we && ~&r_npix) begin
			r_pix[r_npix] <= {rc_we[1], rc_x[17:9], rc_px[31:16], rc_we[0], rc_x[8:0], rc_px[15:0]};
			r_npix <= r_npix + 1'd1;
		end
	end
	case (src_r[9:8])
		2'd0:    r_q <= {38'd0, r_req[src_r[6:0]]};
		2'd1:    r_q <= r_rep[src_r[6:0]];
		default: r_q <= {12'd0, r_pix[src_r[7:0]]};
	endcase
end
issp_probe #(.INSTANCE_ID("R"), .PROBE_W(88), .SOURCE_W(20)) u_issp_r (
	.clk(clk2x),
	.probe({r_on, r_armed, r_npix, r_nrep, r_nreq, r_q}),
	.source(src_r)
);

`endif

///////////////////////   THE ANALOG PICTURE   ////////////////////

// 15 kHz: 512 x 448 as two fields of 224 lines at 12.5 MHz, 16.28 kHz, or the same 224 every field. 31 kHz:
// 448 lines at 25 MHz, 32.55 kHz progressive (docs/HACKS.md, sync positions).
// The display leaves clk2x for clk_vid, 50 MHz (rtl/video/hng64_vidcdc.sv). HDMI's picture
// does not pass here.
wire       cdc_hb, cdc_vb;

hng64_vidcdc u_vidcdc
(
	.clk2x(clk2x), .ce_in(ce_pix),
	.r_in(r), .g_in(g), .b_in(b),
	.hs_in(hsync), .vs_in(vsync), .hb_in(hblank), .vb_in(vblank),
	.clk_vid(clk_vid), .ce_out(vid_ce),
	.r_out(vid_r), .g_out(vid_g), .b_out(vid_b),
	.hs_out(vid_hs), .vs_out(vid_vs), .hb_out(cdc_hb), .vb_out(cdc_vb)
);

assign vid_de = ~(cdc_hb | cdc_vb);

// the field changes in the blanking, a line into VSync; the lines' rate with the picture's own, in vblank
reg f1_q = 1'b0, f1_qq = 1'b0, k15_q = 1'b0;
reg [2:0] rt_q = 3'd0;
always @(posedge clk_vid) begin
	{f1_qq, f1_q}    <= {f1_q, core_f1};
	{vid_15k, k15_q} <= {k15_q, core_15k};
	rt_q             <= {rt_q[1:0], core_rt};
	vid_retimed      <= rt_q[2] ^ rt_q[1];
end
assign vid_f1 = f1_qq;

assign led = dbg_late;

endmodule
