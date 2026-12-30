// SPDX-License-Identifier: GPL-3.0-or-later
//
// arm_host with the memory it has in the core: hng64_host_ddr on hng64_ddram, beside a reader of
// eight-word bursts and a writer that stand for the 3D. The DDR3 port, the board and the ARM are
// sim/host_tb/main.cpp's.

module tb_host #(parameter int POLL = 1024) (
    input  logic        clk1x, clk2x, rst, restart,
    output logic        brd_rst,
    input  logic        traffic,
    output logic        hw_valid,
    input  logic        hw_ready,
    output logic [3:0]  hw_sel,
    output logic [21:0] hw_addr,
    output logic [3:0]  hw_be,
    output logic [31:0] hw_wdata,
    output logic        ev_valid,
    input  logic        ev_ready,
    output logic        ev_vblank, ev_clear,
    output logic [15:0] ev_frame,
    output logic [8:0]  ev_line,
    input  logic [63:0] st_frames,
    input  logic [63:0] st_late,
    input  logic [15:0] vid_frame,
    input  logic [10:0] ps2_key,
    input  logic [31:0] joy0,
    input  logic [15:0] joy0_l,
    input  logic [36:0] pad_ev,
    input  logic [63:0] status,
    output logic [15:0] osd_hide,
    input  logic [63:0] st_mem,
    input  logic [31:0] disp_base,
    output logic signed [4:0] pos_h, pos_v,
    output logic [1:0]  pos_mix,
    output logic [23:0] wait_max,
    output logic        opt_set,
    output logic [15:0] opt_new,
    output logic        str_we,
    output logic [9:0]  str_wa,
    output logic [7:0]  str_wd,
    output logic [5:0]  rq_fill,        // replies waiting in hng64_host_ddr
    input  logic        DDRAM_BUSY,
    output logic [7:0]  DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    input  logic [63:0] DDRAM_DOUT,
    input  logic        DDRAM_DOUT_READY,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic [7:0]  DDRAM_BE,
    output logic        DDRAM_WE
);

    logic        m_read, m_write, m_waitn, m_rvalid;
    logic [31:0] m_addr, m_wdata, m_wdata_hi, m_rdata, m_rdata_hi;
    logic [10:0] m_burst;
    logic [3:0]  m_be, m_be_hi;
    logic [7:0]  inflight;
    logic        idle;
    always_ff @(posedge clk1x) idle <= inflight == 8'd0;

    arm_host #(.POLL(POLL)) dut (
        .clk(clk1x), .rst, .restart, .warm(1'b0), .brd_rst, .brd_idle(idle),
        .m_read, .m_write, .m_addr, .m_burst, .m_be, .m_be_hi, .m_wdata, .m_wdata_hi, .m_waitn,
        .m_rvalid, .m_rdata, .m_rdata_hi,
        .hw_valid, .hw_ready, .hw_sel, .hw_addr, .hw_be, .hw_wdata,
        .ev_valid, .ev_ready, .ev_vblank, .ev_clear, .ev_frame, .ev_line,
        .st_frames, .st_late, .vid_frame,
        .ps2_key, .ps2_mouse(25'd0), .ps2_mouse_ext(16'd0), .joy0, .joy0_l, .joy0_r(16'd0), .pad_ev, .status,
        .st_mem, .disp_base, .pos_h, .pos_v, .pos_mix, .wait_max,
        .osd_hide, .opt_set, .opt_new, .str_we, .str_wa, .str_wd
    );

    // the 3D's part: depth lines read one after the other, and a word written every fourth clock
    logic [27:0] c_addr [0:1];
    logic        c_rd [0:1], c_ready [0:1], c_valid [0:1];
    logic [63:0] c_data;
    logic [11:0] ta;
    logic [9:0]  wa;
    logic [1:0]  wc;
    logic        g_valid, g_ready;
    wire         on = traffic && !brd_rst;
    always_ff @(posedge clk2x) begin
        if (rst) begin ta <= '0; wa <= '0; wc <= '0; g_valid <= 1'b0; end
        else begin
            if (c_ready[0]) ta <= ta + 12'd1;
            wc <= wc + 2'd1;
            if (g_ready) g_valid <= 1'b0;
            if (on && wc == 2'd0 && !g_valid) begin g_valid <= 1'b1; wa <= wa + 10'd1; end
        end
    end
    logic [27:0] h_addr;
    logic        h_rd;
    always_comb begin
        c_addr[0] = 28'hF40_0000 + {10'd0, ta, 6'd0};
        c_rd[0]   = on;
        c_addr[1] = h_addr;
        c_rd[1]   = h_rd;
    end

    logic [28:0] w_addr;
    logic [63:0] w_din;
    logic [7:0]  w_be;
    logic        w_valid, w_ready, w_free;
    hng64_host_ddr u_hddr (
        .clk1x, .clk2x, .rst,
        .m_read, .m_write, .m_addr, .m_burst, .m_be, .m_be_hi, .m_wdata, .m_wdata_hi, .m_waitn,
        .m_rvalid, .m_rdata, .m_rdata_hi,
        .c_addr(h_addr), .c_rd(h_rd), .c_ready(c_ready[1]), .c_valid(c_valid[1]), .c_data,
        .g_addr(29'h07F0_0000 + {19'd0, wa}), .g_din({54'd0, wa}), .g_be(8'hFF), .g_valid, .g_ready,
        .w_addr, .w_din, .w_be, .w_valid, .w_free, .w_ready);
    assign rq_fill = u_hddr.wp - u_hddr.rp;

    hng64_ddram #(.N(2), .PRIO(2'b10), .ORD(2'b01), .LEN({4'd1, 4'd8})) u_ddr (
        .clk(clk2x), .reset(rst),
        .DDRAM_BUSY, .DDRAM_BURSTCNT, .DDRAM_ADDR, .DDRAM_DOUT, .DDRAM_DOUT_READY, .DDRAM_RD,
        .DDRAM_DIN, .DDRAM_BE, .DDRAM_WE,
        .b_req(1'b0), .b_addr(29'd0), .b_din(64'd0), .b_valid(1'b0), .b_last(1'b0), .b_take(),
        .w_addr, .w_din, .w_be, .w_valid, .w_urgent(1'b0), .w_free, .w_ready,
        .c_addr, .c_rd, .c_ready, .c_data, .c_valid, .dbg_inflight(inflight));

endmodule
