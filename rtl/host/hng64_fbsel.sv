// SPDX-License-Identifier: GPL-3.0-or-later
//
// Which framebuffer HDMI shows, on the framework's clock. The buffer with the last whole frame, of three a
// megabyte apart from 0x3F400000, 512 x 448 with 2,048 bytes a line; Crop shows 432 or 360 of its lines, from
// the line the offset names (the middle ones at 0). Before a frame is there, the loading picture.
//
// The framework takes the set at `vbl`'s rise and wants it changed only while it sees that low: what
// stands here when the rise is seen, three clocks after it, is what is shown, and `scan` then tells the
// writer (hng64_fbout) which buffer that was.
//
// WAITING FOR A FRAME (Pinedra's doc/FRAMEWORK_INTERFACE.md, section 17). With a time in `wait_max` the output
// stage is asked to hold its front porch until a frame newer than the one shown is there, or until that time
// has passed since the last take. HDMI's frames then follow the game's, on a screen with a variable refresh
// and a mode faster than 61.65 Hz; the game's own rate depends on nothing here.

module hng64_fbsel (
    input  logic        clk,
    input  logic        vbl,            // any clock
    input  logic        live,           // a frame is there
    input  logic  [1:0] pub,            // the buffer with the last whole one
    input  logic  [1:0] crop,           // 0 off, 1 432 lines, 2 360
    input  logic signed [4:0] crop_ofs,
    input  logic        fill,           // no ratio for the picture
    input  logic [23:0] wait_max,       // clocks from one take to the next at most, 0 not to wait

    output logic [31:0] fb_base,
    output logic [11:0] fb_w, fb_h,
    output logic [13:0] fb_stride,
    output logic        pic_fill,
    output logic  [1:0] scan = 2'd2,
    output logic        hdmi_wait = 1'b0
);
    logic  [2:0] vbl_s = 3'd0;
    logic        vbl_q = 1'b0;
    logic  [1:0] idx = 2'd0;
    logic [23:0] age = 24'd0;
    // the first line shown: 8 or 44, and the offset (-16 to 15) as far as there are lines
    wire signed [7:0] at = (crop == 2'd1 ? 8'sd8 : 8'sd44) + {{3{crop_ofs[4]}}, crop_ofs};
    wire        [8:0] y  = (crop == 2'd0 || at[7]) ? 9'd0 : (crop == 2'd1 && at > 8'sd16) ? 9'd16 : {1'b0, at};
    always_ff @(posedge clk) begin
        vbl_s <= {vbl_s[1:0], vbl};
        vbl_q <= vbl_s[2];
        if (!vbl_s[2]) begin
            idx      <= pub;
            pic_fill <= fill;
            if (live) begin
                fb_base   <= {8'h3F, 4'h4 + {2'b00, pub}, y, 11'd0};
                fb_w      <= 12'd512;
                fb_h      <= crop == 2'd1 ? 12'd432 : crop == 2'd2 ? 12'd360 : 12'd448;
                fb_stride <= 14'd2048;
            end else begin
                fb_base   <= 32'h3000_0000;
                fb_w      <= 12'd640;
                fb_h      <= 12'd480;
                fb_stride <= 14'd2560;
            end
        end
        if (vbl_s[2] && !vbl_q) scan <= idx;

        if (vbl_s[2] && !vbl_q) age <= 24'd0;
        else if (age != '1)     age <= age + 24'd1;
        hdmi_wait <= wait_max != 24'd0 && live && pub == scan && age < wait_max;
    end
endmodule
