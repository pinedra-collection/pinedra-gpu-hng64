// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_fbsel between a game that finishes a frame every 1,622,016 clocks of 10 ns (61.65 Hz), scaled down 64
// times here, and a model of the framework's output stage: a mode of so many lines whose last front porch
// line is repeated while hdmi_wait is 1 (Pinedra's doc/FRAMEWORK_INTERFACE.md, 17.2), the address taken as the
// porch ends. Counted over the frames HDMI shows: the game's frames shown, those never shown, frames shown
// again, and the longest and shortest time between two takes. The buffer rule is hng64_fbout's.

`timescale 1ns/1ps
module probe #(parameter int LINE = 23, LINES = 1000, WAIT = 0, STOP = 0) (
    input  logic clk,
    output int   n_shown, n_lost, n_again, t_max, t_min, n_torn, asked,
    output bit   done
);
    localparam int GAME = 1622016 / 64;
    logic        vbl = 0, live = 1, hdmi_wait, pic_fill;
    logic  [1:0] pub = 0, wr = 1, scan;
    logic [31:0] fb_base;
    logic [11:0] fb_w, fb_h;
    logic [13:0] fb_stride;
    hng64_fbsel dut (.clk, .vbl, .live, .pub, .crop(2'd0), .crop_ofs(5'sd0), .fill(1'b0), .wait_max(24'(WAIT)),
        .fb_base, .fb_w, .fb_h, .fb_stride, .pic_fill, .scan, .hdmi_wait);

    int cyc = 0, gt = 0, gn = 1, x = 0, y = 0, frames = 0, at = 0, last = 0, takes = 0;
    int num [3] = '{0, 0, 0};           // the game's frame in each buffer
    int tk = 0;
    logic [2:0] w_s = 0;
    always_ff @(posedge clk) begin
        cyc <= cyc + 1;
        // the game: a frame whole every GAME clocks (STOP: none after a time), into the buffer neither named nor shown
        gt <= (gt == GAME - 1) ? 0 : gt + 1;
        if (gt == GAME - 1 && !(STOP != 0 && gn > 40)) begin
            num[wr] = gn; pub <= wr; gn <= gn + 1;
        end
        if (gt == 200) wr <= (pub != 0 && scan != 0) ? 2'd0 : (pub != 1 && scan != 1) ? 2'd1 : 2'd2;
        if (gt == 201 && (wr == scan || wr == pub)) n_torn = n_torn + 1;
        // the stage: LINES lines of LINE clocks, the blank level from the porch's end for 40 lines
        w_s <= {w_s[1:0], hdmi_wait};
        if (hdmi_wait) asked = asked + 1;
        if (tk != 0) tk <= tk - 1;
        x <= (x == LINE - 1) ? 0 : x + 1;
        if (x == LINE - 1) begin
            if (y == LINES - 41 && w_s[2]) ;    // one more line of front porch
            else y <= (y == LINES - 1) ? 0 : y + 1;
            if (y == LINES - 41 && !w_s[2]) begin vbl <= 1; tk <= 10; end
            if (y == LINES - 1) vbl <= 0;
        end
        // the take, 100 ns after the rise
        if (tk == 1) begin
            automatic int k = num[fb_base[21:20]];
            takes = takes + 1;
            if (takes > 8) begin
                if (k == last) n_again = n_again + 1;
                else begin n_shown = n_shown + 1; n_lost = n_lost + k - last - 1; end
                if (cyc - at > t_max) t_max = cyc - at;
                if (t_min == 0 || cyc - at < t_min) t_min = cyc - at;
            end
            last = k; at = cyc;
            if (takes == 130) done <= 1;
        end
    end
endmodule

module tb_fbsel;
    bit clk = 0;
    always #5 clk = ~clk;
    localparam int N = 6, G = 1622016 / 64;
    int s[N], l[N], a[N], mx[N], mn[N], t[N], q[N];
    bit d[N];
    // the mode's frame, LINE x LINES clocks: 20,832 is 75 Hz here, 26,040 60 Hz, 13,020 120 Hz
    probe #(.LINE(21), .LINES(992), .WAIT(32000))         p0 (clk, s[0], l[0], a[0], mx[0], mn[0], t[0], q[0], d[0]);
    probe #(.LINE(21), .LINES(992))                       p1 (clk, s[1], l[1], a[1], mx[1], mn[1], t[1], q[1], d[1]);
    probe #(.LINE(21), .LINES(1240), .WAIT(32000))        p2 (clk, s[2], l[2], a[2], mx[2], mn[2], t[2], q[2], d[2]);
    probe #(.LINE(21), .LINES(1240))                      p3 (clk, s[3], l[3], a[3], mx[3], mn[3], t[3], q[3], d[3]);
    probe #(.LINE(21), .LINES(992), .WAIT(32000), .STOP(1)) p4 (clk, s[4], l[4], a[4], mx[4], mn[4], t[4], q[4], d[4]);
    probe #(.LINE(21), .LINES(620), .WAIT(32000))         p5 (clk, s[5], l[5], a[5], mx[5], mn[5], t[5], q[5], d[5]);
    string nm[N] = '{"75 Hz, waiting", "75 Hz", "60 Hz, waiting", "60 Hz", "75 Hz, the game stops", "120 Hz, waiting"};
    int fails = 0;
    task automatic check(bit ok, string what);
        if (!ok) begin $display("FAIL %s", what); fails++; end
    endtask
    initial begin
        wait (d.and() == 1'b1);
        for (int i = 0; i < N; i++) begin
            $display("%-22s game frames shown %3d, never shown %2d, HDMI frames showing one again %2d, take to take %0d to %0d (the game's %0d)", nm[i], s[i], l[i], a[i], mn[i], mx[i], G);
            check(t[i] == 0, {nm[i], ": a buffer shown or named was written"});
        end
        check(l[0] == 0 && a[0] == 0 && mx[0] - mn[0] <= 42, "75 Hz, waiting: not one HDMI frame for each of the game's");
        check(l[5] == 0 && a[5] == 0 && mx[5] - mn[5] <= 42, "120 Hz, waiting: not one HDMI frame for each of the game's");
        check(q[1] == 0 && q[3] == 0, "asked to wait with no time given");
        check(mn[1] == 992 * 21 && mx[1] == 992 * 21 && mn[3] == 1240 * 21 && mx[3] == 1240 * 21, "the mode's frames changed with no time given");
        check(mx[4] >= 32000 && mx[4] <= 32000 + 60, "the game stopped: a frame not at the longest wait");
        check(l[2] <= l[3] + 1, "60 Hz, waiting: more frames lost than without");
        if (fails) $fatal(1, "fbsel: FAIL (%0d)", fails); else $display("fbsel: PASS");
        $finish;
    end
endmodule
