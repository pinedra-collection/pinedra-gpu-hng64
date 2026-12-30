// SPDX-License-Identifier: GPL-3.0-or-later
//
// The finished picture into DDR3, for the framework's HDMI output (docs/HOST_PORT.md, "The picture
// for HDMI"): 512 x 448 pixels of 32 bits, 0x00RRGGBB, 2,048 bytes a line, in one of three buffers a
// megabyte apart. Every line of every frame is mixed whatever the analog output does with it
// (hng64_vtiming), so HDMI has whole progressive frames at 15 kHz too.
//
// A LINE is taken from hng64_vtiming's fp_* into one of two line stores (the even and the odd pixels
// in a RAM each, so a word of two pixels is one read) and, once whole, written as two bursts of 128
// words through hng64_ddram's burst port, GAP clocks apart so the readers get a turn between them.
// The other store takes the next line meanwhile. A line that finds no store free is not written
// (n_drop): the buffer keeps the last frame's line there.
//
// THE BUFFERS. A frame is written into `wr`; when its line 447 is in memory `pub` names it (pub_t
// toggles) and the framework may show it. The next frame goes to the buffer that is neither `pub`
// nor `scan`, the one HDMI last took, chosen when that frame's first line is written, a vblank
// after `pub` changed: `scan` has by then either still the buffer taken before or `pub` itself, and
// neither is written.
//
// `por` is hng64_ddram's reset, and the only one for the bursts: a burst begun is finished whatever
// the board's reset does. `blank` (the board in reset) stops lines being taken and frames being
// named.

module hng64_fbout #(
    parameter logic [7:0] FB_MB = 8'hF4,    // the first buffer's megabyte in the core's window: 0x3F400000
    parameter int         GAP   = 512       // clocks between a line's two bursts
) (
    input  logic        clk,            // clk2x
    input  logic        por,
    input  logic        blank,

    input  logic        fp_we,
    input  logic  [8:0] fp_x,
    input  logic  [8:0] fp_y,
    input  logic [23:0] fp_rgb,
    input  logic        fp_sol,
    input  logic        fp_eol,

    output logic        b_req,
    output logic [28:0] b_addr,
    output logic [63:0] b_din,
    output logic        b_valid,
    output logic        b_last,
    input  logic        b_take,

    output logic  [1:0] pub,            // the buffer with the last whole frame
    output logic        pub_t,          // toggles as pub changes
    output logic        live,           // a frame has been named since the board left reset
    input  logic  [1:0] scan,           // the buffer HDMI took last, steady in this clock
    output logic  [1:0] wr,
    output logic [15:0] n_drop
);

    // ---- the line stores ---------------------------------------------------------------------------
    // each half is free, being filled, whole (and waiting) or being written out
    logic        fill_ok;               // the line coming in has a half
    logic        fill_h;
    logic  [1:0] whole;
    logic  [8:0] whole_y [0:1];
    logic        older;                 // of two whole halves, the one to write first
    logic        dr_act, dr_h;
    logic  [8:0] dr_y;

    wire  first = fp_we && fp_sol;
    // a half for the line that begins: not whole and not being written out
    wire [1:0] busy_h = whole | {dr_act && dr_h, dr_act && !dr_h};
    wire       pick_h = busy_h[0];
    wire       pick_ok = busy_h != 2'b11 && !blank;
    wire       cur_ok = first ? pick_ok : fill_ok;
    wire       cur_h  = first ? pick_h : fill_h;

    logic  [7:0] ra;                    // the pair read next: {burst, word}
    logic [23:0] q_ev, q_od;
    hng64_bram #(.AW(9), .DW(24)) u_even (
        .a_clk(clk), .a_addr({cur_h, fp_x[8:1]}), .a_be({3{fp_we && cur_ok && !fp_x[0]}}), .a_wdata(fp_rgb), .a_rdata(),
        .b_clk(clk), .b_addr({dr_h, ra[7:0]}), .b_rdata(q_ev));
    hng64_bram #(.AW(9), .DW(24)) u_odd (
        .a_clk(clk), .a_addr({cur_h, fp_x[8:1]}), .a_be({3{fp_we && cur_ok && fp_x[0]}}), .a_wdata(fp_rgb), .a_rdata(),
        .b_clk(clk), .b_addr({dr_h, ra[7:0]}), .b_rdata(q_od));

    // ---- writing a line out ------------------------------------------------------------------------
    typedef enum logic [2:0] { D_IDLE, D_PICK, D_PRIME, D_BURST, D_GAP, D_END } d_t;
    d_t          d;
    logic        d_b;                   // the second burst
    logic        need_pick;             // the next line written is a new frame's first
    logic        rd_v;                  // q_* are word rd_i's
    logic  [6:0] rd_i;
    logic [15:0] gap;
    wire         adv = d == D_BURST && rd_v && (!b_valid || b_take);
    assign       ra  = {d_b, d == D_PRIME ? 7'd0 : adv ? rd_i + 7'd1 : rd_i};
    assign       b_req  = d == D_BURST;
    assign       b_addr = {4'b0011, FB_MB + {6'd0, wr}, dr_y, d_b, 7'd0};

    function automatic logic [1:0] other(input logic [1:0] p, input logic [1:0] s);
        if (p == s) other = (p == 2'd0) ? 2'd1 : 2'd0;
        else        other = 2'd3 - p - s;       // of 0, 1 and 2, the one that is neither
    endfunction

    always_ff @(posedge clk) begin
        // a line coming in
        if (first) begin
            fill_ok <= pick_ok;
            fill_h  <= pick_h;
            if (!pick_ok && !blank) n_drop <= n_drop + 16'd1;
        end
        if (fp_we && fp_eol && cur_ok) begin
            whole[cur_h]   <= 1'b1;
            whole_y[cur_h] <= fp_y;
            older          <= !cur_h;       // the other, if it is whole too
            fill_ok        <= 1'b0;
        end

        // writing out
        case (d)
        D_IDLE: if (whole != 2'b00) begin
            logic h;
            h = (whole == 2'b11) ? older : whole[1];
            dr_act   <= 1'b1;
            dr_h     <= h;
            dr_y     <= whole_y[h];
            whole[h] <= 1'b0;
            d_b      <= 1'b0;
            d        <= D_PICK;
        end
        D_PICK: begin
            if (need_pick) begin
                wr        <= other(pub, scan);
                need_pick <= 1'b0;
            end
            d <= D_PRIME;
        end
        D_PRIME: begin                      // the store reads word 0 of the burst
            rd_v <= 1'b1;
            rd_i <= 7'd0;
            d    <= D_BURST;
        end
        D_BURST: begin
            if (b_take) b_valid <= 1'b0;
            if (adv) begin
                b_valid <= 1'b1;
                b_din   <= {8'h00, q_od, 8'h00, q_ev};
                b_last  <= rd_i == 7'd127;
                if (rd_i == 7'd127) rd_v <= 1'b0;
                else                rd_i <= rd_i + 7'd1;
            end
            if (b_take && b_last) begin
                gap <= 16'd0;
                d   <= d_b ? D_END : D_GAP;
            end
        end
        D_GAP: begin
            gap <= gap + 16'd1;
            if (gap == 16'(GAP - 1)) begin d_b <= 1'b1; d <= D_PRIME; end
        end
        default: begin                      // D_END
            dr_act <= 1'b0;
            if (dr_y == 9'd447 && !blank) begin
                pub       <= wr;
                pub_t     <= !pub_t;
                live      <= 1'b1;
                need_pick <= 1'b1;
            end
            d <= D_IDLE;
        end
        endcase

        if (blank) begin
            whole   <= 2'b00;
            fill_ok <= 1'b0;
            live    <= 1'b0;
            n_drop  <= 16'd0;
        end
        if (por) begin
            d <= D_IDLE; dr_act <= 1'b0; dr_h <= 1'b0; b_valid <= 1'b0; b_last <= 1'b0; rd_v <= 1'b0;
            whole <= 2'b00; fill_ok <= 1'b0; fill_h <= 1'b0; older <= 1'b0;
            wr <= 2'd0; pub <= 2'd2; pub_t <= 1'b0; live <= 1'b0; need_pick <= 1'b1; n_drop <= 16'd0;
        end
    end

endmodule
