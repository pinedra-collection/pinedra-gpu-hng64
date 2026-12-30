// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_core with the command file reader in front, as HyperNG64.sv connects them. The SDRAM is the
// vendored controller over a chip model; DDR3 is main.cpp's model of the DDRAM port.

module tb_core (
    input  logic        clk1x,
    input  logic        clk2x,
    input  logic        clk3d,
    input  logic        por,
    input  logic        reset,
    input  logic        flip,
    input  logic        ilace, prog,
    input  logic signed [4:0] pos_h, pos_v,
    input  logic        border,
    input  logic  [1:0] mix,
    output logic        slow, retimed,

    input  logic        ioctl_download,
    input  logic        ioctl_wr,
    input  logic  [7:0] ioctl_dout,
    output logic        ioctl_wait,

    output logic [63:0] st_frames,
    output logic [63:0] st_late,
    output logic [15:0] vid_frame,
    output logic  [8:0] vid_pass,
    output logic        vid_pass_v,
    output logic        board_reset,
    output logic        showing,            // the display has the last finished 3D frame
    output logic        ev_done,            // a LINE or VBLANK goes on
    output logic        late_now,           // a line's pass could not start in time, this clock
    output logic [15:0] pass_max = 16'd0,   // the longest pass while pass_en, in clk2x clocks (a line is 3,840)
    input  logic        pass_en,

    output logic  [1:0] fb_pub,
    output logic        fb_live,
    input  logic  [1:0] fb_scan,
    output logic [15:0] fb_drop,
    output logic        pan_on,

    input  logic        DDRAM_BUSY,
    output logic  [7:0] DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    input  logic [63:0] DDRAM_DOUT,
    input  logic        DDRAM_DOUT_READY,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic  [7:0] DDRAM_BE,
    output logic        DDRAM_WE,

    output logic        ce_pix,
    output logic        f1,
    output logic        hblank,
    output logic        vblank,
    output logic        hsync,
    output logic        vsync,
    output logic  [7:0] r,
    output logic  [7:0] g,
    output logic  [7:0] b
);

    logic        hw_valid, hw_ready, ev_valid, ev_ready, ev_vblank, ev_clear;
    logic  [3:0] hw_sel, hw_be;
    logic [21:0] hw_addr;
    logic [31:0] hw_wdata;
    logic [15:0] ev_frame;
    logic  [8:0] ev_line;

    assign ev_done = ev_valid && ev_ready;
    assign showing = dut.shown_valid == dut.show_valid && dut.shown_plane == dut.show_plane;
    assign vid_pass   = dut.vid_pass;
    assign vid_pass_v = dut.vid_pass_v;
    assign pan_on     = dut.pan_on;

    hng64_host_file u_file (
        .clk(clk1x), .reset(reset),
        .ioctl_download(ioctl_download), .ioctl_wr(ioctl_wr), .ioctl_dout(ioctl_dout),
        .ioctl_wait(ioctl_wait),
        .hw_valid(hw_valid), .hw_ready(hw_ready), .hw_sel(hw_sel), .hw_addr(hw_addr),
        .hw_be(hw_be), .hw_wdata(hw_wdata),
        .ev_valid(ev_valid), .ev_ready(ev_ready), .ev_vblank(ev_vblank), .ev_clear(ev_clear),
        .ev_frame(ev_frame), .ev_line(ev_line));

    wire  [15:0] SDRAM_DQ;
    wire  [12:0] SDRAM_A;
    wire   [1:0] SDRAM_BA;
    wire         SDRAM_DQML, SDRAM_DQMH, SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS;
    wire         SDRAM_CLK, SDRAM_CKE;

    logic [31:0] dvid;
    logic [15:0] p_len = 16'd0;
    assign late_now = dvid[13];
    always_ff @(posedge clk2x) begin
        p_len <= dvid[10] ? p_len + 16'd1 : 16'd0;
        if (pass_en && p_len > pass_max) pass_max <= p_len;
    end

    hng64_core dut (
        .clk1x(clk1x), .clk2x(clk2x), .clk3d(clk3d), .por(por), .reset(reset),
        .hw_valid(hw_valid), .hw_ready(hw_ready), .hw_sel(hw_sel), .hw_addr(hw_addr),
        .hw_be(hw_be), .hw_wdata(hw_wdata),
        .ev_valid(ev_valid), .ev_ready(ev_ready), .ev_vblank(ev_vblank), .ev_clear(ev_clear),
        .ev_frame(ev_frame), .ev_line(ev_line),
        .st_frames(st_frames), .st_late(st_late), .vid_frame(vid_frame),
        .board_reset(board_reset), .flip(flip), .ilace(ilace), .prog(prog), .pos_h(pos_h), .pos_v(pos_v), .mix(mix), .border(border), .slow(slow), .retimed(retimed),
        .fb_pub(fb_pub), .fb_pub_t(), .fb_live(fb_live), .fb_scan(fb_scan), .fb_drop(fb_drop),
        .m_read(1'b0), .m_write(1'b0), .m_addr(32'd0), .m_burst(11'd0), .m_be(4'd0), .m_be_hi(4'd0),
        .m_wdata(32'd0), .m_wdata_hi(32'd0), .m_waitn(), .m_rvalid(), .m_rdata(), .m_rdata_hi(),
        .SDRAM_A(SDRAM_A), .SDRAM_DQ(SDRAM_DQ), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
        .SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE),
        .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(SDRAM_CLK),
        .SDRAM_CKE(SDRAM_CKE),
        .DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
        .DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
        .DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE),
        .ce_pix(ce_pix), .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .f1(f1),
        .r(r), .g(g), .b(b),
        .dbg_layer_off(6'd0), .dbg_late(), .dbg_ddr_inflight(), .dbg_3d(), .dbg_3d_tri(),
        .dbg_3d_up(), .dbg_vid(dvid), .dbg_spr(), .dbg_tq(), .dbg_sc(), .dbg_rc());

    sdram_chip_model_wide #(.MB(32)) u_chip (
        .clk(clk2x), .SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS),
        .SDRAM_nCAS(SDRAM_nCAS));

endmodule
