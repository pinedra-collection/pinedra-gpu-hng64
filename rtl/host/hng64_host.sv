// SPDX-License-Identifier: GPL-3.0-or-later
//
// The board's side of the ARM: one stream of writes in the game's order (hw_*), and the two commands
// that wait for the video (ev_*), as the ring reader (arm_host) gives them out. docs/HOST_PORT.md has
// the targets and their addresses.
//
//   hw_sel 0-4  the video's memories and registers (hng64_vbus), a write a clock
//          5    tile VRAM, through a FIFO to the SDRAM controller
//          6    the display list; its word 0x80 queues it (hng64_3d)
//          7    the 3D's buffer registers and texture wrap table
//          8    the set-up: where the ROM regions are, the game's flags, and "go", which lets the
//               video and the 3D out of reset
//
// hw_ready is low while a target cannot take the write: the FIFO full, a display list being copied
// into the queue, or an upload with no slot free. So the ring waits, not the game.
//
// ev_*: a command is held up until ev_ready. LINE goes on once the video has started the pass that
// renders its line of its frame (hng64_vtiming, vid_pass), or has passed it, which is counted.
// VBLANK goes on when the vblank with its number has come, the sprite list has been copied and, with
// ev_clear, the 3D frame has been ended; one that comes late is done at the next vblank. A vblank
// without a VBLANK command copies nothing, so the sprites and the 3D stay as they were.
//
// Everything is clk1x except the video's snapshot handshake and the SDRAM port, clk2x; the two clocks'
// registers cross as they are (hng64_core.sv).

module hng64_host (
    input  logic        clk1x,
    input  logic        clk2x,
    input  logic        reset,          // clk1x: power-up, or arm_host's brd_rst
    output logic        board_reset,    // clk1x: until the set-up's go

    input  logic        hw_valid,
    output logic        hw_ready,
    input  logic  [3:0] hw_sel,
    input  logic [21:0] hw_addr,        // word address in the target
    input  logic  [3:0] hw_be,          // hw_be[3] = bits 31:24
    input  logic [31:0] hw_wdata,

    input  logic        ev_valid,
    output logic        ev_ready,
    input  logic        ev_vblank,      // 0 LINE, 1 VBLANK
    input  logic        ev_clear,       // VBLANK: end the 3D frame
    input  logic [15:0] ev_frame,
    input  logic  [8:0] ev_line,        // LINE

    output logic [63:0] st_frames,      // {uploads finished, 3D frames finished, ended, VBLANKs done}
    output logic [63:0] st_late,        // {passes not run, passes late, LINEs that came late, vblanks at which the 3D was late}

    // the set-up
    output logic [27:0] scr_base, scr_size, spr_base, spr_size,
    output logic [27:0] tex_base, tex_size, vert_base, vert_size,
    output logic        samsho,         // init_ss64's m_samsho64_3d_hack
    output logic        pal3d_fixed,    // init_roadedge's m_roadedge_3d_hack

    // hng64_vbus
    output logic        v_we,
    output logic  [2:0] v_sel,
    output logic [13:0] v_addr,
    output logic  [3:0] v_be,
    output logic [31:0] v_wdata,

    // tile VRAM, clk2x: hng64_sdram's write port
    output logic [16:0] tv_addr,
    output logic  [3:0] tv_be,
    output logic [31:0] tv_wdata,
    output logic        tv_we,
    input  logic        tv_ready,

    // hng64_3d
    output logic  [7:0] fbcontrol [0:3],    // 0x30000000, as MAME's m_fbcontrol
    output logic [31:0] fbscroll,           // 0x30000008
    output logic  [7:0] texwrap [0:31],     // 0x30000010
    output logic        dl_we,
    output logic  [6:0] dl_addr,
    output logic  [3:0] dl_be,
    output logic [31:0] dl_wdata,
    output logic        dl_up,
    input  logic        dl_busy,            // a display list is being copied into the queue
    input  logic        dl_upbusy,          // an upload must wait
    output logic        fr_end,             // one clock: the 3D frame ends
    input  logic        fr_busy,            // the last one has not reached the queue
    input  logic        fin_t,              // clk3d: toggles as a 3D frame is finished
    input  logic        upd_t,              // clk3d: toggles as an upload is finished

    // hng64_vtiming, clk2x
    input  logic [15:0] vid_frame,          // vblanks since power-up
    input  logic  [8:0] vid_pass,           // the last pass started, of the frame after vid_frame
    input  logic        vid_pass_v,         // ... one has
    input  logic [15:0] vid_nlate,          // passes that began late, and that were not run
    input  logic [15:0] vid_nskip,
    input  logic        vb_snap,            // one clock: the sprite list may be copied
    output logic        vb_done,            // and the video may go on
    output logic        snapshot,           // hng64_vbus's copy
    input  logic        snapshot_done
);

    localparam logic [3:0] T_TVRAM = 4'd5, T_DL = 4'd6, T_3D = 4'd7, T_SETUP = 4'd8;

    // ---- the write stream ------------------------------------------------------------------------
    logic tv_room;
    wire  dl_hold  = dl_up || dl_busy;      // the copy reads the list and the wrap table
    wire  is_up    = hw_addr[7];            // 0x20300200
    logic run;                              // the set-up's go
    always_comb
        if (run && board_reset) hw_ready = 1'b0;            // go is written, the reset still ends
        else case (hw_sel)
            T_TVRAM: hw_ready = tv_room;
            T_DL:    hw_ready = is_up ? !(dl_up || dl_upbusy) : !dl_hold;
            T_3D:    hw_ready = !dl_hold;
            default: hw_ready = 1'b1;
        endcase
    wire take = hw_valid && hw_ready;

    logic [9:0] settle;
    always_ff @(posedge clk1x) begin
        v_we    <= take && hw_sel < T_TVRAM;
        v_sel   <= hw_sel[2:0];
        v_addr  <= hw_addr[13:0];
        v_be    <= hw_be;
        v_wdata <= hw_wdata;

        dl_we    <= take && hw_sel == T_DL && hw_addr[21:7] == '0;
        dl_up    <= take && hw_sel == T_DL && hw_addr[21:0] == 22'h80;
        dl_addr  <= hw_addr[6:0];
        dl_be    <= hw_be;
        dl_wdata <= hw_wdata;

        if (take && hw_sel == T_3D)
            for (int k = 0; k < 4; k++) if (hw_be[k]) begin
                if (hw_addr == 22'd0) fbcontrol[3 - k] <= hw_wdata[8*k +: 8];
                if (hw_addr == 22'd2) fbscroll[8*k +: 8] <= hw_wdata[8*k +: 8];
                if (hw_addr >= 22'd4 && hw_addr < 22'd12)
                    texwrap[{3'(hw_addr[3:0] - 4'd4), 2'(3 - k)}] <= hw_wdata[8*k +: 8];
            end

        if (take && hw_sel == T_SETUP)
            case (hw_addr[3:0])
                4'd0:    scr_base  <= hw_wdata[27:0];
                4'd1:    scr_size  <= hw_wdata[27:0];
                4'd2:    spr_base  <= hw_wdata[27:0];
                4'd3:    spr_size  <= hw_wdata[27:0];
                4'd4:    tex_base  <= hw_wdata[27:0];
                4'd5:    tex_size  <= hw_wdata[27:0];
                4'd6:    vert_base <= hw_wdata[27:0];
                4'd7:    vert_size <= hw_wdata[27:0];
                4'd8:    {pal3d_fixed, samsho} <= hw_wdata[1:0];
                4'd15:   run <= hw_wdata[0];
                default: ;
            endcase

        // At least 1,024 clocks of reset (16 us): DDR3 replies still on their way are for the last run.
        if (!(&settle)) settle <= settle + 10'd1;
        if (reset) begin
            run    <= 1'b0;
            settle <= 10'd0;
        end
        if (board_reset) begin
            fbscroll <= 32'd0;
            for (int i = 0; i < 4; i++)  fbcontrol[i] <= 8'd0;
            for (int i = 0; i < 32; i++) texwrap[i] <= 8'h08;   // MAME's machine_start (hng64.cpp:2179)
        end
        board_reset <= reset || !run || !(&settle);       // registered, so both clock domains see one clean edge
    end

    // tile VRAM: the controller writes 16 bits a transaction, so a word takes it some 25 clk2x clocks
    hng64_afifo #(.DW(53), .AW(8)) u_tv (
        .wclk(clk1x), .wrst(reset), .w_valid(hw_valid && hw_sel == T_TVRAM), .w_ready(tv_room),
        .w_data({hw_addr[16:0], hw_be, hw_wdata}), .w_count(),
        .rclk(clk2x), .rrst(reset), .r_valid(tv_we), .r_ready(tv_ready),
        .r_data({tv_addr, tv_be, tv_wdata}));

    // ---- the commands that wait --------------------------------------------------------------------
    wire signed [15:0] ahead = vid_frame - ev_frame;        // vblanks since the command's
    logic line_past, vb_due;
    logic ev_new;                           // the command came with this clock
    logic vb_take, vb_fin;                  // clk2x: this vblank's is being done, is done
    logic vb_fin_1x;

    always_ff @(posedge clk1x) begin
        // a clock behind ev_*, so cleared with it
        line_past <= ev_valid && !ev_ready && !ev_vblank &&
                     (ahead > 16'sd0 || (ahead == 16'sd0 && vid_pass_v && vid_pass >= ev_line));
        vb_due    <= ev_valid && !ev_ready && ev_vblank && ahead >= 16'sd0 && !(ev_clear && fr_busy);
        vb_fin_1x <= vb_fin;
        ev_new    <= !ev_valid || ev_ready;
    end
    logic line_new;                         // line_past is for the command's first clock
    always_ff @(posedge clk1x) line_new <= ev_new;
    assign ev_ready = ev_valid && (ev_vblank ? vb_fin_1x : line_past);

    // The vblank: vb_snap comes a clock after vid_frame steps, and the decision needs vb_due for the
    // new count, so it is taken eight clocks later.
    logic [7:0] snap_d;
    logic       vb_run;
    always_ff @(posedge clk2x) begin
        snap_d   <= {snap_d[6:0], vb_snap};
        vb_take  <= snap_d[7] && vb_due && !board_reset;
        snapshot <= snap_d[7] && vb_due && !board_reset;
        // no copy: the video goes on with the lists it has. In reset the copy never answers.
        vb_done  <= (snap_d[7] && !(vb_due && !board_reset)) || snapshot_done || (board_reset && vb_run);
        if (board_reset || snapshot_done) vb_run <= 1'b0;
        else if (vb_take) vb_run <= 1'b1;
        if (snapshot_done) vb_fin <= 1'b1;
        else if (!vb_due || board_reset) vb_fin <= 1'b0;
    end

    // ---- the status words --------------------------------------------------------------------------
    logic        take_1x, take_2x;          // vb_take, two clk2x clocks long
    logic        snap_1x, snap_2x;
    logic  [2:0] fin_s, upd_s;
    logic [15:0] n_vb, n_end, n_fin, n_upd, n_late3d, n_lateline;
    always_ff @(posedge clk2x) begin
        take_2x <= vb_take;
        snap_2x <= snap_d[7];
    end
    logic take_h, snap_h;
    always_ff @(posedge clk2x) begin
        take_h <= vb_take || take_2x;
        snap_h <= snap_d[7] || snap_2x;
    end
    assign st_frames = {n_upd, n_fin, n_end, n_vb};
    logic [15:0] nlate_1x, nskip_1x;
    assign st_late   = {nskip_1x, nlate_1x, n_lateline, n_late3d};
    always_ff @(posedge clk1x) begin
        nlate_1x <= vid_nlate;
        nskip_1x <= vid_nskip;
        take_1x <= take_h;
        snap_1x <= snap_h;
        fr_end  <= take_h && !take_1x && ev_clear;
        fin_s   <= {fin_s[1:0], fin_t};
        upd_s   <= {upd_s[1:0], upd_t};
        if (board_reset) begin
            {n_vb, n_end, n_fin, n_upd, n_late3d, n_lateline} <= '0;
        end else begin
            if (ev_ready && ev_vblank)       n_vb  <= n_vb + 16'd1;
            if (fr_end)                      n_end <= n_end + 16'd1;
            if (fin_s[2] != fin_s[1])        n_fin <= n_fin + 16'd1;
            if (upd_s[2] != upd_s[1])        n_upd <= n_upd + 16'd1;
            if (snap_h && !snap_1x && n_end != n_fin)      n_late3d   <= n_late3d + 16'd1;
            if (ev_ready && !ev_vblank && line_new)        n_lateline <= n_lateline + 16'd1;
        end
    end

endmodule
