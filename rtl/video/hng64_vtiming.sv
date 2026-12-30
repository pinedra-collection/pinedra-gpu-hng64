// SPDX-License-Identifier: GPL-3.0-or-later
//
// Display timing, and the order hng64_video.sv renders lines in.
//
// MAME's screen (hng64.h:218-229): a 25 MHz pixel clock, 768 x 528 total, 512 x 448 visible,
// 61.65 Hz. At clk2x, 125 MHz, a pixel is exactly five clocks. MAME gives no sync positions; the
// ones here are ours (HACKS.md). The board draws 264 lines a field, interlaced, which MAME runs
// as 528 progressive lines. The passes below are MAME's, every line of every frame; `ilace` picks
// what goes out (INTERLACED, below).
//
// LINES ARE RENDERED TWO AHEAD. A pass of hng64_video with `line` = L renders line L into its
// line buffers while the mixer emits line L-1 at the block's own pace, not the pixel clock's.
// Those pixels go into an output line buffer, and the display reads the previous line's copy of
// it. So the pass started as display line d begins has L = d + 2: its output, line d + 1, is
// ready before d + 1 is shown. The passes for lines 0 and 1 run in the last two blanked lines,
// and a last pass at d = 446 re-renders 447 to flush it out, as sim/video_tb does.
//
// FLIP SCREEN turns the picture 180 degrees within the game's window, all layers at once: the pass
// for display line d renders the window's mirror line (447 - d for a 448-line window at 0), and the
// output buffer is read mirrored in x. The schedule is
// otherwise unchanged. `flip` is taken once a frame, in vblank, so no frame is drawn half each
// way. MAME has no flip for this board; the check is the unflipped frame rotated (sim/core_tb).
//
// VBLANK. From line 448, once no pass is running or waiting, `snapshot` says the sprite list may be
// copied (hng64_host.sv decides whether it is), and when `snapshot_done` answers the engine's frame
// starts (`frame_start`), 78 blanked lines before line 0 is due.
//
// 15 KHZ (`ilace`, taken in vblank): each frame goes out as one field of 264 lines of 768 pixels
// at 12.5 MHz, 16.28 kHz, the even lines of one frame and the odd lines of the next; with `prog` the even
// lines of every frame, 240p's way. A line of the field takes two of the raster's lines here (a pair): pair
// p shows line 2p - 2 of an even field and 2p - 1 of an odd one, so that the line under it has been rendered
// too (`mix`), and the buffer's row holds until the pair's end. HSync stays in step from field to
// field, 264 lines apart. VSync begins and ends with an HSync's beginning in the even field and half a
// line before that place in the odd one, the two places receivers tell the fields apart by (Pinedra's
// doc/FRAMEWORK_INTERFACE.md, section 30): the odd field's lines then lie half a line below the even's.
// `f1` is 1 while the odd lines show. Nothing else changes: the passes, the vblank and what the
// ARM reads are the frame's.
//
// POSITION (`pos_h`, `pos_v`: Pinedra's doc/CORE.md, section 7). The syncs move against the picture, 2 pixels
// earlier a step of H and a line earlier a step of V. From the line before VSync's on, the picture is
// black. The other guards of that section never come up here: HSync stays 64 pixels from the picture
// on both sides, and VSync's end is 8 lines or more (31 kHz: 56) before the field's end. Taken at line 520,
// after the last VSync and before the next one's earliest.
//
// FLICKER (`mix`, the same section): each line of an interlaced field mixed with the line under it, which is
// the other field's; 1 three parts to one, 2 half and half. The window's last line is shown as it is.
//
// THE FINISHED PICTURE. A pixel from the mixer goes into the output buffer three clocks later, and
// in those clocks gets the place it has on the screen (fp_x, fp_y: flip turns x, as the buffer's
// read does) and, where the ARM's panel lies, the panel's pixel in its place (hng64_panel). The same
// pixels go out as fp_*, black outside the game's window, for the picture's writer (hng64_fbout):
// what the display shows a line later is what HDMI's buffer gets.
//
// THE PANEL is 132 x 70 pixels, 8 from the window's top and 8 from its right edge, so it is whole
// in every set's window. Its row for line L is asked for as the pass that renders L starts, a pass
// before L's pixels come through; the rows of even and odd lines are kept apart (pan_bank).
//
// THE BORDER (`border`) is for a Sinden light gun, whose camera finds the screen by a white outline: the window's
// outermost pixels white, 16 at the sides and the bottom and 8 at the top, where the scores are, and inside
// that 4 black ones, so that nothing bright in the game touches the white. Over the panel, and not turned by flip.
// The widths are KonamiM2's default for its 512 x 384 monitor (decoryah/Arcade-KonamiM2_MiSTer, rtl/m2_guns.sv). Taken in vblank.
//
// FOR THE ARM. vid_frame counts the vblanks, at line 448; vid_pass is the last line whose pass has
// started since, once vid_pass_v says one has. It is the line before flip turns it. The raster runs
// from power-up, with a black picture until the board is out of reset (`blank`), so the OSD can be
// seen before the ARM's program has started.

module hng64_vtiming (
    input  logic        clk,            // clk2x
    input  logic        reset,          // power-up only
    input  logic        blank,          // the board is in reset: no picture
    input  logic        flip,
    input  logic        ilace,          // 15 kHz, a field a frame
    input  logic        prog,           // ... of the even lines every time
    input  logic signed [4:0] pos_h,    // the picture right by 2 pixels a step
    input  logic signed [4:0] pos_v,    // ... and down by a line
    input  logic  [1:0] mix,            // interlaced: a line with the one under it, 1 3:1, 2 1:1
    input  logic        border,         // the light gun's
    input  logic  [9:0] vis_x0,         // the game's window (hng64_vbus.sv), taken in vblank
    input  logic  [9:0] vis_y0,
    input  logic  [9:0] vis_w,
    input  logic  [9:0] vis_h,

    output logic        ce_pix,
    output logic        hsync,
    output logic        vsync,
    output logic        hblank,
    output logic        vblank,
    output logic        f1,             // interlaced: the field of the odd lines
    output logic        slow,           // the lines are 15 kHz ones
    output logic        retimed = 1'b0, // toggles as the lines' or the fields' length changes
    output logic  [7:0] r,
    output logic  [7:0] g,
    output logic  [7:0] b,

    // the render passes
    output logic        line_start,
    output logic  [8:0] line,
    output logic        frame_start,
    input  logic        busy,
    output logic        snapshot,
    input  logic        snapshot_done,
    input  logic        px_we,
    input  logic  [8:0] px_x,
    input  logic [23:0] px_rgb,

    // the ARM's panel (hng64_panel)
    input  logic        pan_on,         // shown, this frame
    output logic        pan_get = 1'b0, // a row is wanted, a clock's pulse
    output logic  [6:0] pan_row,
    output logic        pan_bank,
    output logic  [7:0] pan_col,        // the column of the pixel going through, and its row's bank
    output logic        pan_sel,
    input  logic [15:0] pan_px,         // RGB565, two clocks after pan_col

    // the finished picture
    output logic        fp_we = 1'b0,
    output logic  [8:0] fp_x,
    output logic  [8:0] fp_y,
    output logic [23:0] fp_rgb,
    output logic        fp_sol,         // a line's first pixel to come (x 511 when flipped)
    output logic        fp_eol,         // ... and its last

    output logic [15:0] vid_frame,
    output logic  [8:0] vid_pass,
    output logic        vid_pass_v,

    // since the board left reset: passes whose line began before the last pass had ended, and
    // passes never run, their line not drawn, because they had still not started a line later
    output logic [15:0] n_late = 16'd0,
    output logic [15:0] n_skip = 16'd0,
    output logic        dbg_late,      // sticky: a pass could not start when its line began
    output logic  [2:0] dbg_sched      // {a pass late this clock, frame_pend, pend}
);

    logic late_now;
    // the video block's busy, registered (from its engines into line_start it missed clk2x by
    // 1.5 ns). It rises a clock after the block sees a start, so the registered copy is current two
    // clocks after one: ls_d and fs_d cover the clock between.
    logic busy_q = 1'b0, ls_d = 1'b0, fs_d = 1'b0;
    always_ff @(posedge clk) begin
        busy_q <= busy;
        ls_d   <= line_start;
        fs_d   <= frame_start;
    end

    localparam logic [9:0] HTOTAL = 10'd768, HVIS = 10'd512, VTOTAL = 10'd528, VVIS = 10'd448;
    // ours, MAME gives none: centred in the blanking, 96-pixel porches
    localparam logic [9:0] HS_START = 10'd608, HS_END = 10'd672;
    localparam logic [9:0] VS_START = 10'd452, VS_END = 10'd456;
    // 15 kHz, in the raster's lines and pixels here: the even field's VSync is three lines long from the
    // HSync's start (pixel 608 of a line is 448 of its second raster line) in the twelfth line after its last
    localparam logic [9:0] VS_IL = 10'd473, VS_IL_LEN = 10'd6, VS_IL_H = 10'd448;

    logic [2:0] div;
    logic [9:0] h;
    logic [9:0] v;
    // what the display reads by: the pixel and the line of the picture, the counters themselves
    // unless interlaced
    logic [9:0] xo = 10'd0, yo = 10'd0;
    logic       il_f = 1'b0, fld = 1'b0;                // this frame's mode, and its field
    logic       pr_f = 1'b0;
    logic       vfld = 1'b0;                            // the field the next VSync begins
    logic [1:0] mix_f = 2'd0;
    logic [9:0] yo1 = 10'd1;                            // yo + 1

    // the window, taken once a frame in vblank as flip is
    logic [9:0] wx0 = 10'd0, wy0 = 10'd0, ww = 10'd512, wh = 10'd448;
    logic [9:0] wx1 = 10'd512, wy1 = 10'd448;   // wx0 + ww, wy0 + wh (10 bits, as the sum was), latched with them
    logic [9:0] wmir = 10'd511;                 // wx0 + wx0 + ww - 1: flip's x and this add up to it
    localparam logic [9:0] PAN_W = 10'd132, PAN_H = 10'd70, PAN_GAP = 10'd8;
    logic [9:0] pn_x0 = 10'd372, pn_x1 = 10'd504, pn_y0 = 10'd8, pn_y1 = 10'd78;

    // ---- the pixel clock and the counters ------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (reset) begin
            div <= 3'd0;
            h <= 10'd0;
            v <= 10'd0;
        end else begin
            div <= (div == 3'd4) ? 3'd0 : div + 3'd1;
            if (div == 3'd4) begin
                if (h == HTOTAL - 10'd1) begin
                    h <= 10'd0;
                    v <= (v == VTOTAL - 10'd1) ? 10'd0 : v + 10'd1;
                end else begin
                    h <= h + 10'd1;
                end
            end
        end
    end

    // a line begins on the clock the counters show h = 0 with the pixel strobe about to fire
    // registered a clock ahead: div == 3 on the last pixel is the clock before div == 4 on it
    // (decoded in place it missed clk2x by 1.1 ns into the window registers)
    logic line_begin = 1'b0;
    always_ff @(posedge clk) line_begin <= !reset && (div == 3'd3) && (h == HTOTAL - 10'd1);
    wire [9:0] v_next = (v == VTOTAL - 10'd1) ? 10'd0 : v + 10'd1;

    // xo: a pixel is two of the counter's when interlaced, and a line starts with an even v
    always_ff @(posedge clk) begin
        if (reset) xo <= 10'd0;
        else if (div == 3'd4) begin
            if (!il_f) xo <= (h == HTOTAL - 10'd1) ? 10'd0 : h + 10'd1;
            else if (h[0]) xo <= (h == HTOTAL - 10'd1 && !v_next[0]) ? 10'd0 : xo + 10'd1;
        end
        // yo changes with v
        if (line_begin) begin
            yo  <= il_f ? {v_next[9:1], 1'b0} - (fld ? 10'd1 : 10'd2) : v_next;
            yo1 <= il_f ? {v_next[9:1], 1'b0} - (fld ? 10'd0 : 10'd1) : v_next;
        end
    end

    // ---- render passes -----------------------------------------------------------------------------
    // the pass started as line v_next begins: its L, and whether there is one
    // registered: v holds for the whole line before line_begin, so they are current when used
    // (from v through the wrap and compare into pend missed clk2x by 2.6 ns)
    logic [9:0] pass_l;
    logic       pass_due;
    always_ff @(posedge clk) begin
        logic [9:0] l;
        l = v_next + 10'd2;
        if (l >= VTOTAL) l = l - VTOTAL;
        pass_l   <= l;
        pass_due <= (l <= VVIS);                        // 0..447, and 448 for the flush
    end

    logic       pend;                                   // a pass is due and has not started
    logic [8:0] pend_line;
    logic       pend_flush;
    logic [9:0] out_line;                               // what the running pass emits
    logic       out_valid;
    logic       frame_pend;                             // the engine's frame, waiting for idle
    // The list is copied once no pass is running or waiting (the flush pass of 447 goes first), and
    // no pass starts during the copy: a pass reading the engine's copy as it is rewritten saw a
    // candidate's zoom go to 0 under it (fatfurwa, hardware).
    logic       snap_pend, snap_run;
    logic       flip_f = 1'b0;                          // flip, for the frame being drawn

    // the mode and the field. A VSync moved up begins before line 450, so its field is known ahead of
    // the picture's (vfld), before the earliest: line 437 at 31 kHz, 442 at 15
    logic signed [4:0] ph = 5'sd0, pv = 5'sd0;
    logic [9:0] hs_b = HS_START, hs_e = HS_END, vs_b = VS_START, vs_e = VS_END, vs_h = 10'd0;
    logic [9:0] vg_b = VS_START - 10'd1, f1_l = VS_START + 10'd2;
    wire  [9:0] dh = {{4{ph[4]}}, ph, 1'b0}, dv = {{5{pv[4]}}, pv};
    assign slow = il_f;
    always_ff @(posedge clk) begin
        if (line_begin && v_next == 10'd430) vfld <= ilace && !prog && !fld;
        if (line_begin && v_next == 10'd450) begin
            il_f  <= ilace;
            pr_f  <= ilace && prog;
            fld   <= ilace && !prog && !fld;
            mix_f <= (ilace && !prog && mix != 2'd3) ? mix : 2'd0;
            if (il_f != ilace || pr_f != (ilace && prog)) retimed <= ~retimed;
        end
        if (line_begin && v_next == 10'd520) begin
            ph <= pos_h;
            pv <= pos_v;
        end
        hs_b <= HS_START - dh;
        hs_e <= HS_END - dh;
        vs_h <= il_f ? VS_IL_H - {dh[8:0], 1'b0} : 10'd0;
        vs_b <= il_f ? VS_IL - {9'd0, vfld} - {dv[8:0], 1'b0} : VS_START - dv;
        vs_e <= vs_b + (il_f ? VS_IL_LEN : VS_END - VS_START);
        vg_b <= il_f ? VS_IL - 10'd3 - {dv[8:0], 1'b0} : VS_START - 10'd1 - dv;
        f1_l <= vs_b + 10'd2;
        // f1 a line into the VSync
        if (!il_f) f1 <= 1'b0;
        else if (line_begin && v_next == f1_l) f1 <= vfld;
        if (reset) f1 <= 1'b0;
    end

    logic       bd_on = 1'b0;
    logic [9:0] bd_x0, bd_x1, bd_y0, bd_y1, bk_x0, bk_x1, bk_y0, bk_y1;     // inside the white, inside the black
    localparam logic [9:0] bw = 10'd16;
    always_ff @(posedge clk) if (line_begin && v_next == 10'd450) begin
        flip_f <= flip;
        wx0 <= vis_x0;
        wy0 <= vis_y0;
        ww <= vis_w;
        wh <= vis_h;
        wx1 <= vis_x0 + vis_w;
        wy1 <= vis_y0 + vis_h;
        bd_on <= border;
    end
    // a clock behind the window, one adder each: from the bus's registers they missed clk2x by 1.9 ns
    always_ff @(posedge clk) begin
        wmir <= wx0 + wx1 - 10'd1;
        pn_x0 <= wx1 - (PAN_GAP + PAN_W);
        pn_x1 <= wx1 - PAN_GAP;
        pn_y0 <= wy0 + PAN_GAP;
        pn_y1 <= wy0 + (PAN_GAP + PAN_H);
        bd_x0 <= wx0 + bw;
        bd_x1 <= wx1 - bw;
        bd_y0 <= wy0 + 10'd8;
        bd_y1 <= wy1 - bw;
        bk_x0 <= wx0 + (bw + 10'd4);
        bk_x1 <= wx1 - (bw + 10'd4);
        bk_y0 <= wy0 + 10'd12;
        bk_y1 <= wy1 - (bw + 10'd4);
    end
    // flip turns the game's window, not the raster: line y of it shows y0 + y1 - y (fatfurwa's
    // lines 16-447 onto themselves); lines outside the window are not shown, so any line will do
    function automatic logic [8:0] flip_line(input logic [8:0] l);
        logic [9:0] m;
        m = wy0 + wy0 + wh - 10'd1 - {1'b0, l};
        flip_line = ({1'b0, l} >= wy0 && {1'b0, l} < wy0 + wh) ? m[8:0] : l;
    endfunction
    wire in_x = (xo >= wx0) && (xo < wx1) && (xo < HVIS);
    wire in_y = (yo >= wy0) && (yo < wy1) && (yo < VVIS);
    // registered for the output below: they change entering div 0 and are used at div 3, so a
    // clock late they are still this pixel's (from v through the compares into the 24 colour
    // registers it missed clk2x by 0.8 ns)
    logic in_x_q = 1'b0, in_y_q = 1'b0, in_y1_q = 1'b0;
    logic hs_q = 1'b0, va_gt = 1'b0, va_eq = 1'b0, ve_gt = 1'b0, ve_eq = 1'b0, vh_ge = 1'b0;
    always_ff @(posedge clk) begin
        in_x_q  <= in_x;
        in_y_q  <= in_y && v < vg_b;
        in_y1_q <= yo1 < wy1 && yo1 < VVIS;             // there is a line under this one
        hs_q    <= xo >= hs_b && xo < hs_e;
        va_gt   <= v > vs_b;
        va_eq   <= v == vs_b;
        ve_gt   <= v > vs_e;
        ve_eq   <= v == vs_e;
        vh_ge   <= h >= vs_h;
    end

    always_ff @(posedge clk) begin
        line_start <= 1'b0;
        frame_start <= 1'b0;
        snapshot <= 1'b0;
        late_now <= 1'b0;
        pan_get <= 1'b0;
        if (reset) begin
            pend <= 1'b0;
            dbg_late <= 1'b0;
            out_valid <= 1'b0;
            frame_pend <= 1'b0;
            snap_pend <= 1'b0;
            snap_run <= 1'b0;
            vid_frame <= 16'd0;
            vid_pass_v <= 1'b0;
        end else begin
            if (line_begin) begin
                // the last pass has not started, or has not finished, when the next is due
                if (pass_due && (pend || busy_q)) dbg_late <= 1'b1;
                if (pass_due && (pend || busy_q)) n_late <= n_late + 16'd1;
                if (pass_due && pend)             n_skip <= n_skip + 16'd1;
                late_now <= pass_due && (pend || busy_q);
                if (pass_due) begin
                    pend       <= 1'b1;
                    pend_flush <= (pass_l == VVIS);
                    pend_line  <= (pass_l == VVIS) ? 9'(VVIS - 1) : pass_l[8:0];
                end
                if (v_next == VVIS) begin               // vblank begins
                    snap_pend  <= 1'b1;
                    vid_frame  <= vid_frame + 16'd1;
                    vid_pass_v <= 1'b0;
                end
            end
            if (snap_pend && !pend && !busy_q && !line_start && !ls_d) begin
                snapshot  <= 1'b1;
                snap_pend <= 1'b0;
                snap_run  <= 1'b1;
            end
            if (pend && !busy_q && !line_start && !ls_d && !frame_pend && !frame_start && !fs_d
                && !snap_run && !snapshot) begin
                line_start <= 1'b1;
                line <= flip_f ? flip_line(pend_line) : pend_line;
                pend <= 1'b0;
                vid_pass <= pend_line;
                // the panel's row for pend_line, which the pass after this one emits
                pan_get  <= pan_on && !pend_flush && {1'b0, pend_line} >= pn_y0 && {1'b0, pend_line} < pn_y1;
                pan_row  <= 7'(pend_line - pn_y0[8:0]);
                pan_bank <= pend_line[0];
                if (pend_line == 9'd0) vid_pass_v <= 1'b1;
                // the pixels this pass emits are the line before, except the flush's
                out_valid <= pend_flush || (pend_line != 9'd0);
                out_line  <= pend_flush ? 10'(VVIS - 1) : 10'(pend_line) - 10'd1;
            end
            // the block only takes frame_start when idle
            if (snapshot_done) begin
                frame_pend <= 1'b1;
                snap_run   <= 1'b0;
            end
            if (frame_pend && !busy_q && !line_start && !ls_d && !fs_d) begin
                frame_start <= 1'b1;
                frame_pend  <= 1'b0;
            end
            if (blank) {n_skip, n_late} <= '0;
        end
    end

    // ---- the output line buffer, eight lines ---------------------------------------------------------
    // Line X is written while X - 1 is due and its row again eight lines on. 31 kHz reads X in its own
    // line; at 15 kHz X is read from a line or two late over two lines, and as the line under X - 1.
    logic [23:0] obuf [0:4095];
    logic [23:0] obuf_q;

    initial for (int i = 0; i < 4096; i++) obuf[i] = 24'd0;

    // a pixel's three clocks from the mixer: `a` its place on the screen; `b` whether that is in the
    // window and under the panel, whose pixel has been asked for; `c` with the panel's pixel there
    logic        a_we = 1'b0, b_we = 1'b0, c_we = 1'b0, a_v, b_v, c_v, b_in, c_in, b_hit, c_hit, b_bd, b_bk;
    logic  [8:0] a_x, b_x, c_x, a_dx, b_dx, c_dx;
    logic  [9:0] a_line, b_line, c_line;
    logic [23:0] a_rgb, b_rgb, c_rgb;
    wire  [23:0] pan_rgb = {pan_px[15:11], pan_px[15:13], pan_px[10:5], pan_px[10:9], pan_px[4:0], pan_px[4:2]};
    wire  [23:0] c_out   = c_hit ? pan_rgb : c_rgb;
    assign pan_col = 8'(a_dx - pn_x0[8:0]);
    assign pan_sel = a_line[0];
    always_ff @(posedge clk) begin
        a_we   <= px_we;
        a_v    <= out_valid;
        a_x    <= px_x;
        a_dx   <= flip_f ? 9'(wmir - {1'b0, px_x}) : px_x;
        a_line <= out_line;
        a_rgb  <= px_rgb;
        b_we   <= a_we;
        b_v    <= a_v;
        b_x    <= a_x;
        b_dx   <= a_dx;
        b_line <= a_line;
        b_rgb  <= a_rgb;
        b_in   <= {1'b0, a_dx} >= wx0 && {1'b0, a_dx} < wx1 && a_line >= wy0 && a_line < wy1;
        b_hit  <= pan_on && {1'b0, a_dx} >= pn_x0 && {1'b0, a_dx} < pn_x1 && a_line >= pn_y0 && a_line < pn_y1;
        b_bd   <= bd_on && ({1'b0, a_dx} < bd_x0 || {1'b0, a_dx} >= bd_x1 || a_line < bd_y0 || a_line >= bd_y1);
        b_bk   <= bd_on && ({1'b0, a_dx} < bk_x0 || {1'b0, a_dx} >= bk_x1 || a_line < bk_y0 || a_line >= bk_y1);
        c_we   <= b_we;
        c_v    <= b_v;
        c_x    <= b_x;
        c_dx   <= b_dx;
        c_line <= b_line;
        c_rgb  <= b_bk ? {24{b_bd}} : b_rgb;
        c_in   <= b_in;
        c_hit  <= b_hit && b_in && !b_bk;
        fp_we  <= c_we && c_v;
        fp_x   <= c_dx;
        fp_y   <= c_line[8:0];
        fp_rgb <= (c_in && !blank) ? c_out : 24'd0;
        fp_sol <= c_x == 9'd0;
        fp_eol <= c_x == 9'd511;
    end

    always_ff @(posedge clk) begin
        if (c_we && c_v) obuf[{c_line[2:0], c_x}] <= c_out;              // c_x is 0-511
        obuf_q <= obuf[{(il_f && h[0]) ? yo1[2:0] : yo[2:0], flip_f ? 9'(wx0 + wx0 + ww - 10'd1 - xo) : xo[8:0]}];
    end

    // The buffer is read on every clock, so obuf_q holds pixel h from the clock after the counters reach it
    // (div 1). A pixel at 15 kHz has two of the counter's: in the first the line is read, in the second the
    // line under it. The mixed pixel stands at div 3, where everything the display sees is registered
    // together; ce_pix marks the clock it is all valid on.
    function automatic logic [7:0] mixed(input logic [7:0] a, input logic [7:0] b, input logic even);
        logic [9:0] s;
        s = (even ? {1'b0, a, 1'b0} + {1'b0, b, 1'b0} : {1'b0, a, 1'b0} + {2'b00, a} + {2'b00, b}) + 10'd2;
        return s[9:2];
    endfunction
    logic [23:0] q1, qa, mx;
    wire  [23:0] qb = in_y1_q ? q1 : qa;
    always_ff @(posedge clk) begin
        q1 <= obuf_q;
        if (div == 3'd2 && !h[0]) qa <= q1;
        mx <= !il_f ? q1 : (mix_f == 2'd0) ? qa :
              {mixed(qa[23:16], qb[23:16], mix_f[1]), mixed(qa[15:8], qb[15:8], mix_f[1]), mixed(qa[7:0], qb[7:0], mix_f[1])};
    end
    wire        px_go = (div == 3'd3) && !(il_f && !h[0]);
    always_ff @(posedge clk) begin
        ce_pix <= px_go;
        if (px_go) begin
            hblank    <= !in_x_q;
            vblank    <= !in_y_q;
            hsync     <= hs_q;
            vsync     <= (va_gt || (va_eq && vh_ge)) && !(ve_gt || (ve_eq && vh_ge));
            {r, g, b} <= (in_x_q && in_y_q && !blank) ? mx : 24'd0;
        end
    end

    assign dbg_sched = {late_now, frame_pend, pend};

endmodule
