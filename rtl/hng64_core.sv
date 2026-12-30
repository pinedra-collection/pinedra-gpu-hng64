// SPDX-License-Identifier: GPL-3.0-or-later
//
// The HNG64's video and 3D, less the MiSTer framework: everything HyperNG64.sv connects to the SDRAM
// and DDR3 ports, the video output and the ARM's commands. The board's CPUs, I/O and sound are the
// ARM's (README.md). It has to build in Verilator, where sim/core_tb gives the
// commands.
//
// CLOCKS, all from one PLL:
//   clk1x   62.5 MHz   the ARM's writes, hps_io
//   clk2x   125 MHz    SDRAM, DDR3, the video (a pixel every five clocks)
//   clk3d   100 MHz    the 3D (hng64_3d), treated as unrelated
// clk2x is exactly twice clk1x, so registers cross between them as they are and a one-clock
// clk2x pulse bound for clk1x is stretched to two.
//
// RESETS. `por` (the PLL not locked) resets the raster, the SDRAM and the DDR3 transport, which then
// run on. `reset` (the framework's, or arm_host's brd_rst) holds the video and the 3D until the ARM
// has written the set-up and its go (hng64_host).

module hng64_core (
    input  logic        clk1x,
    input  logic        clk2x,
    input  logic        clk3d,
    input  logic        por,
    input  logic        reset,          // clk1x

    // the ARM's commands, clk1x (hng64_host, docs/HOST_PORT.md): writes, and LINE and VBLANK
    input  logic        hw_valid,
    output logic        hw_ready,
    input  logic  [3:0] hw_sel,
    input  logic [21:0] hw_addr,        // word address in the target
    input  logic  [3:0] hw_be,          // hw_be[3] = bits 31:24
    input  logic [31:0] hw_wdata,
    input  logic        ev_valid,
    output logic        ev_ready,
    input  logic        ev_vblank,
    input  logic        ev_clear,
    input  logic [15:0] ev_frame,
    input  logic  [8:0] ev_line,

    // for its status words, clk1x but vid_frame, clk2x
    output logic [63:0] st_frames,
    output logic [63:0] st_late,
    output logic [15:0] vid_frame,      // vblanks since power-up
    output logic        board_reset,

    // arm_host's DDR3 master, clk1x (hng64_host_ddr)
    input  logic        m_read,
    input  logic        m_write,
    input  logic [31:0] m_addr,
    input  logic [10:0] m_burst,
    input  logic  [3:0] m_be, m_be_hi,
    input  logic [31:0] m_wdata, m_wdata_hi,
    output logic        m_waitn,
    output logic        m_rvalid,
    output logic [31:0] m_rdata, m_rdata_hi,

    // the picture for HDMI, clk2x (hng64_fbout): the buffer with the last whole frame, of three
    // from FB_BASE a megabyte apart, and the one HDMI took last
    output logic  [1:0] fb_pub,
    output logic        fb_pub_t,       // toggles as fb_pub changes
    output logic        fb_live,        // a frame has been written since the board left reset
    input  logic  [1:0] fb_scan,
    output logic [15:0] fb_drop,        // lines not written

    input  logic        flip,           // the picture turned 180 degrees, from the next frame
    input  logic        ilace,          // 15 kHz: a field a frame (hng64_vtiming)
    input  logic        prog,           // ... of the even lines every time
    input  logic signed [4:0] pos_h, pos_v,     // the analog picture's position, and its flicker filter
    input  logic        border,         // a Sinden light gun's white border
    input  logic  [1:0] mix,

    // SDRAM
    output logic [12:0] SDRAM_A,
    inout  wire  [15:0] SDRAM_DQ,
    output logic        SDRAM_DQML,
    output logic        SDRAM_DQMH,
    output logic  [1:0] SDRAM_BA,
    output logic        SDRAM_nCS,
    output logic        SDRAM_nWE,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_CLK,
    output logic        SDRAM_CKE,

    // DDR3, the core's window at 0x30000000
    input  logic        DDRAM_BUSY,
    output logic  [7:0] DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    input  logic [63:0] DDRAM_DOUT,
    input  logic        DDRAM_DOUT_READY,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic  [7:0] DDRAM_BE,
    output logic        DDRAM_WE,

    // video, clk2x
    output logic        ce_pix,
    output logic        f1,
    output logic        slow,           // what goes out is 15 kHz
    output logic        retimed,        // toggles as the lines' or the fields' length changes
    output logic        hsync,
    output logic        vsync,
    output logic        hblank,
    output logic        vblank,
    output logic  [7:0] r,
    output logic  [7:0] g,
    output logic  [7:0] b,

    // debug, for the ISSP probes
    input  logic  [5:0] dbg_layer_off,  // the OSD's debug page: tilemaps 0-3, sprites, 3D; 0 = on
    output logic        dbg_late,       // sticky: a line's pass started late
    output logic  [7:0] dbg_ddr_inflight,
    output logic [11:0] dbg_3d,         // {dl_upbusy, dl_busy, state[3:0], queued[5:0]}
    output logic        dbg_3d_tri,     // clk3d pulses
    output logic        dbg_3d_up,      // clk1x pulses
    // clk2x: {w_urgent, w_valid, c_ready[7:0], c_rd[7:0], vtiming {late now, frame_pend, pend},
    //         video busy[7:0], vbusy, line_start, frame_start}; DDR3 clients 6 and 7 read 0
    output logic [31:0] dbg_vid,
    output logic [48:0] dbg_spr,        // the sprite engine's state (hng64_sprite dbg_q)
    output logic [185:0] dbg_tq,        // clk2x: the tilemap engines' state (hng64_video dbg_tq)
    output logic  [59:0] dbg_sc,        // clk2x: sprite pixels a frame (hng64_video dbg_sc)
    output logic [154:0] dbg_rc         // clk2x: the sprite engine's ports (hng64_video dbg_rc)
);

    // The 3D's buffers in DDR3, above every set's ROM image: textures0 in blocks (16 MB), the depth
    // plane (1 MB), two colour planes (512 KB each).
    localparam logic [27:0] D3_TEX = 28'hE000000, D3_DEPTH = 28'hF000000,
                            D3_COL0 = 28'hF100000, D3_COL1 = 28'hF180000;
    // the picture's three buffers, a megabyte each from 0x3F400000, and the ARM's word for its panel
    // (docs/HOST_PORT.md)
    localparam logic  [7:0] FB_MB   = 8'hF4;
    localparam logic [27:0] PAN_CTL = 28'h100_8010;
    logic        show_valid, show_plane, shown_valid, shown_plane;
    logic [27:0] plane_base [0:1];

    // ---- the ARM's side --------------------------------------------------------------------------
    logic [27:0] scr_base, scr_size, spr_base, tex_base, tex_size, vert_base, vert_size;
    logic        samsho, pal3d_fixed;
    logic        v_we;
    logic  [2:0] v_sel;
    logic [13:0] v_addr;
    logic  [3:0] v_be;
    logic [31:0] v_wdata;
    logic [16:0] tv_addr;
    logic  [3:0] tv_be;
    logic [31:0] tv_wdata;
    logic        tv_we, tv_ready;
    logic  [7:0] fbcontrol [0:3];
    logic [31:0] fbscroll;
    logic  [7:0] texwrap [0:31];
    logic        dl_we, dl_up, dl_busy, dl_upbusy;
    logic  [6:0] dl_addr;
    logic  [3:0] dl_be;
    logic [31:0] dl_wdata;
    logic        fr_end, fr_busy, fin_t, upd_t;
    logic  [8:0] vid_pass;
    logic [15:0] vid_nlate, vid_nskip;
    logic        vid_pass_v, vb_snap, vb_done, snapshot, snapshot_done;

    hng64_host u_host (
        .clk1x(clk1x), .clk2x(clk2x), .reset(reset), .board_reset(board_reset),
        .hw_valid(hw_valid), .hw_ready(hw_ready), .hw_sel(hw_sel), .hw_addr(hw_addr),
        .hw_be(hw_be), .hw_wdata(hw_wdata),
        .ev_valid(ev_valid), .ev_ready(ev_ready), .ev_vblank(ev_vblank), .ev_clear(ev_clear),
        .ev_frame(ev_frame), .ev_line(ev_line),
        .st_frames(st_frames), .st_late(st_late), .vid_nlate(vid_nlate), .vid_nskip(vid_nskip),
        .scr_base(scr_base), .scr_size(scr_size), .spr_base(spr_base), .spr_size(),
        .tex_base(tex_base), .tex_size(tex_size), .vert_base(vert_base), .vert_size(vert_size),
        .samsho(samsho), .pal3d_fixed(pal3d_fixed),
        .v_we(v_we), .v_sel(v_sel), .v_addr(v_addr), .v_be(v_be), .v_wdata(v_wdata),
        .tv_addr(tv_addr), .tv_be(tv_be), .tv_wdata(tv_wdata), .tv_we(tv_we), .tv_ready(tv_ready),
        .fbcontrol(fbcontrol), .fbscroll(fbscroll), .texwrap(texwrap),
        .dl_we(dl_we), .dl_addr(dl_addr), .dl_be(dl_be), .dl_wdata(dl_wdata), .dl_up(dl_up),
        .dl_busy(dl_busy), .dl_upbusy(dl_upbusy), .fr_end(fr_end), .fr_busy(fr_busy),
        .fin_t(fin_t), .upd_t(upd_t),
        .vid_frame(vid_frame), .vid_pass(vid_pass), .vid_pass_v(vid_pass_v),
        .vb_snap(vb_snap), .vb_done(vb_done), .snapshot(snapshot), .snapshot_done(snapshot_done));

    // ---- SDRAM: tile VRAM ---------------------------------------------------------------------------
    logic [16:0] vram_addr;
    logic        vram_rd, vram_ready, vram_valid;
    logic [31:0] vram_data;

    hng64_sdram u_sdram (
        .clk(clk2x), .clk_ram(clk1x), .init(por), .reset(por),
        .SDRAM_A(SDRAM_A), .SDRAM_DQ(SDRAM_DQ), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
        .SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE),
        .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(SDRAM_CLK),
        .SDRAM_CKE(SDRAM_CKE),
        .v_addr(vram_addr), .v_rd(vram_rd), .v_ready(vram_ready), .v_data(vram_data),
        .v_valid(vram_valid),
        .w_addr(tv_addr), .w_we(tv_we), .w_be(tv_be), .w_data(tv_wdata), .w_ready(tv_ready));

    // ---- DDR3: the two tile ROMs, the 3D's four readers and writer, arm_host and the panel -------------
    localparam int NDDR = 8;            // scrtile, sprtile, verts, textures, depth, 3D line, arm_host, panel
    logic [25:0] srom_addr, prom_addr;
    logic        srom_rd, prom_rd;
    logic [63:0] ddr_data;
    logic [27:0] c_addr [0:NDDR-1];
    logic        c_rd [0:NDDR-1];
    logic        c_ready [0:NDDR-1];
    logic        c_valid [0:NDDR-1];
    logic [27:0] v3_addr, t3_addr, z3_addr, f3_addr, w3_addr;
    logic        v3_rd, t3_rd, z3_rd, f3_rd;
    logic [63:0] w3_data;
    logic  [7:0] w3_be;
    logic        w3_valid, w3_urgent, w3_ready;
    logic [28:0] dw_addr;
    logic [63:0] dw_data;
    logic  [7:0] dw_be;
    logic        dw_valid, dw_ready, dw_free;
    logic [27:0] h_addr;
    logic        h_rd;
    logic [27:0] pn_addr;
    logic        pn_rd;
    logic        fbw_req, fbw_valid, fbw_last, fbw_take;
    logic [28:0] fbw_addr;
    logic [63:0] fbw_din;

    // The tile ROMs' bases are on 1 MB boundaries (docs/HOST_PORT.md), so only the top eight bits are
    // added: the full 28-bit add from an engine's address into the arbiter's queue missed clk2x by
    // 1.4 ns.
    always_comb begin
        c_addr[0] = {scr_base[27:20] + {2'd0, srom_addr[25:20]}, srom_addr[19:0]};
        c_rd[0] = srom_rd;
        c_addr[1] = {spr_base[27:20] + {2'd0, prom_addr[25:20]}, prom_addr[19:0]};
        c_rd[1] = prom_rd;
        c_addr[2] = v3_addr;                            c_rd[2] = v3_rd;
        c_addr[3] = t3_addr;                            c_rd[3] = t3_rd;
        c_addr[4] = z3_addr;                            c_rd[4] = z3_rd;
        c_addr[5] = f3_addr;                            c_rd[5] = f3_rd;
        c_addr[6] = h_addr;                             c_rd[6] = h_rd;
        c_addr[7] = pn_addr;                            c_rd[7] = pn_rd;
    end

    // arm_host's reads, and its writes ahead of the 3D's
    hng64_host_ddr u_hddr (
        .clk1x(clk1x), .clk2x(clk2x), .rst(por),
        .m_read(m_read), .m_write(m_write), .m_addr(m_addr), .m_burst(m_burst), .m_be(m_be),
        .m_be_hi(m_be_hi), .m_wdata(m_wdata), .m_wdata_hi(m_wdata_hi), .m_waitn(m_waitn),
        .m_rvalid(m_rvalid), .m_rdata(m_rdata), .m_rdata_hi(m_rdata_hi),
        .c_addr(h_addr), .c_rd(h_rd), .c_ready(c_ready[6]), .c_valid(c_valid[6]), .c_data(ddr_data),
        .g_addr({4'b0011, w3_addr[27:3]}), .g_din(w3_data), .g_be(w3_be), .g_valid(w3_valid),
        .g_ready(w3_ready),
        .w_addr(dw_addr), .w_din(dw_data), .w_be(dw_be), .w_valid(dw_valid), .w_free(dw_free), .w_ready(dw_ready));

    // the tile ROM, sprite ROM, 3D line fetch and the panel's row feed a line that must be ready when
    // it is shown; the ARM waits on its ring, whose reads are few (docs/HOST_PORT.md)
    hng64_ddram #(.N(NDDR), .PRIO(8'b11100011), .ORD(8'b00011100),
                  .LEN({4'd8, 4'd1, 4'd8, 4'd8, 4'd4, 4'd1, 4'd1, 4'd1})) u_ddr (
        .clk(clk2x), .reset(por),
        .DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
        .DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
        .DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE),
        .w_addr(dw_addr), .w_din(dw_data), .w_be(dw_be),
        .w_valid(dw_valid), .w_urgent(w3_urgent), .w_free(dw_free), .w_ready(dw_ready),
        .b_req(fbw_req), .b_addr(fbw_addr), .b_din(fbw_din), .b_valid(fbw_valid), .b_last(fbw_last),
        .b_take(fbw_take),
        .c_addr(c_addr), .c_rd(c_rd), .c_ready(c_ready), .c_data(ddr_data), .c_valid(c_valid),
        .dbg_inflight(dbg_ddr_inflight));

    // ---- video ------------------------------------------------------------------------------------
    logic [31:0] videoregs [0:13];
    logic [31:0] tcram [0:23];
    logic [31:0] spriteregs0, spriteregs1;
    logic [23:0] bg_rgb;
    logic  [9:0] vis_x0, vis_y0, vis_w, vis_h;
    logic        screen_dis;
    logic [13:0] sram_addr;
    logic        sram_rd;
    logic [31:0] sram_data;
    logic [11:0] pal_a;
    logic [31:0] pal_d;
    logic        line_start, frame_start, vbusy, px_we;
    logic  [7:0] vid_busy;
    logic  [2:0] vid_sched;
    logic  [8:0] line, px_x;
    logic [23:0] px_rgb;
    logic        pan_on, pan_get, pan_bank, pan_sel;
    logic  [6:0] pan_row;
    logic  [7:0] pan_col;
    logic [15:0] pan_px;
    logic        fp_we, fp_sol, fp_eol;
    logic  [8:0] fp_x, fp_y;
    logic [23:0] fp_rgb;

    hng64_vbus u_vbus (
        .clk1x(clk1x), .clk2x(clk2x), .reset(board_reset),
        .v_we(v_we), .v_sel(v_sel), .v_addr(v_addr), .v_be(v_be),
        .v_wdata(v_wdata), .fbcontrol0(fbcontrol[0]),
        .videoregs(videoregs), .tcram(tcram), .spriteregs0(spriteregs0),
        .spriteregs1(spriteregs1), .bg_rgb(bg_rgb),
        .vis_x0(vis_x0), .vis_y0(vis_y0), .vis_w(vis_w), .vis_h(vis_h),
        .screen_dis(screen_dis),
        .snapshot(snapshot), .snapshot_done(snapshot_done),
        .sram_addr(sram_addr), .sram_data(sram_data), .pal_a(pal_a), .pal_d(pal_d));

    hng64_video u_video (
        .clk(clk2x), .reset(board_reset),
        .frame_start(frame_start), .line_start(line_start), .line(line), .busy(vbusy),
        .dbg_layer_off(dbg_layer_off),
        .videoregs(videoregs), .tcram(tcram),
        .spriteregs0(spriteregs0), .spriteregs1(spriteregs1), .bg_rgb(bg_rgb),
        .screen_dis(screen_dis),
        .scr_half(scr_size[26:1]),
        .vram_addr(vram_addr), .vram_rd(vram_rd), .vram_ready(vram_ready), .vram_data(vram_data),
        .vram_valid(vram_valid),
        .srom_addr(srom_addr), .srom_rd(srom_rd), .srom_ready(c_ready[0]),
        .srom_data(ddr_data), .srom_valid(c_valid[0]),
        .sram_addr(sram_addr), .sram_rd(sram_rd), .sram_data(sram_data),
        .prom_addr(prom_addr), .prom_rd(prom_rd), .prom_ready(c_ready[1]),
        .prom_data(ddr_data), .prom_valid(c_valid[1]),
        .pal_a(pal_a), .pal_d(pal_d),
        .vis_y0(vis_y0), .vis_h(vis_h), .fbcontrol0(fbcontrol[0]), .fbcontrol2(fbcontrol[2]),
        .pal3d_fixed(pal3d_fixed),
        .fbscroll(fbscroll),
        .show_valid(show_valid), .show_plane(show_plane),
        .shown_valid(shown_valid), .shown_plane(shown_plane), .plane_base(plane_base),
        .d3_addr(f3_addr), .d3_rd(f3_rd), .d3_ready(c_ready[5]), .d3_data(ddr_data),
        .d3_valid(c_valid[5]),
        .px_we(px_we), .px_x(px_x), .px_rgb(px_rgb),
        .dbg_busy(vid_busy), .dbg_spr(dbg_spr), .dbg_tq(dbg_tq), .dbg_sc(dbg_sc), .dbg_rc(dbg_rc), .dbg_we(), .dbg_x(), .dbg_pix());

    hng64_vtiming u_timing (
        .clk(clk2x), .reset(por), .blank(board_reset), .flip(flip), .ilace(ilace), .prog(prog), .pos_h(pos_h), .pos_v(pos_v), .mix(mix), .border(border), .slow(slow), .retimed(retimed),
        .vis_x0(vis_x0), .vis_y0(vis_y0), .vis_w(vis_w), .vis_h(vis_h),
        .ce_pix(ce_pix), .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank), .f1(f1),
        .r(r), .g(g), .b(b),
        .line_start(line_start), .line(line), .frame_start(frame_start), .busy(vbusy),
        .snapshot(vb_snap), .snapshot_done(vb_done),
        .px_we(px_we), .px_x(px_x), .px_rgb(px_rgb),
        .pan_on(pan_on), .pan_get(pan_get), .pan_row(pan_row), .pan_bank(pan_bank),
        .pan_col(pan_col), .pan_sel(pan_sel), .pan_px(pan_px),
        .fp_we(fp_we), .fp_x(fp_x), .fp_y(fp_y), .fp_rgb(fp_rgb), .fp_sol(fp_sol), .fp_eol(fp_eol),
        .vid_frame(vid_frame), .vid_pass(vid_pass), .vid_pass_v(vid_pass_v),
        .n_late(vid_nlate), .n_skip(vid_nskip),
        .dbg_late(dbg_late), .dbg_sched(vid_sched));

    hng64_panel #(.CTL(PAN_CTL)) u_panel (
        .clk(clk2x), .reset(board_reset), .frame_start(frame_start),
        .get(pan_get), .row(pan_row), .bank(pan_bank), .on(pan_on),
        .d_addr(pn_addr), .d_rd(pn_rd), .d_ready(c_ready[7]), .d_valid(c_valid[7]), .d_data(ddr_data),
        .col(pan_col), .sel(pan_sel), .px(pan_px));

    hng64_fbout #(.FB_MB(FB_MB)) u_fbout (
        .clk(clk2x), .por(por), .blank(board_reset),
        .fp_we(fp_we), .fp_x(fp_x), .fp_y(fp_y), .fp_rgb(fp_rgb), .fp_sol(fp_sol), .fp_eol(fp_eol),
        .b_req(fbw_req), .b_addr(fbw_addr), .b_din(fbw_din), .b_valid(fbw_valid), .b_last(fbw_last),
        .b_take(fbw_take),
        .pub(fb_pub), .pub_t(fb_pub_t), .live(fb_live), .scan(fb_scan), .wr(), .n_drop(fb_drop));

    // ---- 3D ---------------------------------------------------------------------------------------------
    assign plane_base[0] = D3_COL0;
    assign plane_base[1] = D3_COL1;

    hng64_3d u_3d (
        .clk1x(clk1x), .clk2x(clk2x), .clk3d(clk3d), .reset(board_reset),
        .dl_we(dl_we), .dl_addr(dl_addr), .dl_be(dl_be), .dl_wdata(dl_wdata), .dl_up(dl_up),
        .dl_busy(dl_busy), .dl_upbusy(dl_upbusy), .texwrap(texwrap),
        .fr_end(fr_end), .fr_busy(fr_busy), .fin_t(fin_t), .upd_t(upd_t),
        .have3d(tex_size != 28'd0 && vert_size != 28'd0), .samsho(samsho),
        .vert_base(vert_base), .vert_len(vert_size[24:1]),
        .tex_rom(tex_base), .tex_groups(tex_size[24:13]), .tex_blocked(D3_TEX),
        .depth_base(D3_DEPTH), .plane_base(plane_base),
        .show_valid(show_valid), .show_plane(show_plane),
        .shown_valid(shown_valid), .shown_plane(shown_plane),
        .v_addr(v3_addr), .v_rd(v3_rd), .v_ready(c_ready[2]), .v_valid(c_valid[2]),
        .t_addr(t3_addr), .t_rd(t3_rd), .t_ready(c_ready[3]), .t_valid(c_valid[3]),
        .z_addr(z3_addr), .z_rd(z3_rd), .z_ready(c_ready[4]), .z_valid(c_valid[4]),
        .d_data(ddr_data),
        .w_addr(w3_addr), .w_data(w3_data), .w_be(w3_be), .w_valid(w3_valid),
        .w_urgent(w3_urgent), .w_ready(w3_ready),
        .dbg_state(dbg_3d[9:6]), .dbg_queued(dbg_3d[5:0]), .dbg_tri(dbg_3d_tri));
    assign dbg_3d[11:10] = {dl_upbusy, dl_busy};
    assign dbg_3d_up     = dl_up;
    always_comb begin
        dbg_vid = {w3_urgent, w3_valid, 16'd0, vid_sched, vid_busy, vbusy, line_start, frame_start};
        for (int i = 0; i < NDDR; i++) begin
            dbg_vid[14 + i] = c_rd[i];
            dbg_vid[22 + i] = c_ready[i];
        end
    end

endmodule
