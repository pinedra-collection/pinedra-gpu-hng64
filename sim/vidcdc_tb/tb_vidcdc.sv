// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_vidcdc on HyperNG64's rasters: the picture leaves clk2x (125 MHz) for clk_vid (50 MHz, rising
// edges together every 40 ns as on the PLL). 31 kHz: a pixel every five clk2x clocks, two of clk_vid.
// 15 kHz: 264 lines of 768, a pixel every ten and four, a VSync that starts inside a line. Each is
// run at every phase of the pixel enable against the shared edge: every source pixel (its hcount, carried
// in the RGB) has to come out once and in order, the enables evenly apart, the syncs where they were.

`timescale 1ns/1ps
`default_nettype none

module cdc_probe #(parameter int PH = 0,         // the clk2x divider's start
                   parameter bit SLOW = 0) (
    input  wire clk,
    input  wire clk2x,
    output int  first_c, last_c, npix, hs_period, vs_in_line, vs_len, ce_bad,
    output bit  ordered, done
);
    localparam int DIV = SLOW ? 10 : 5, CE = SLOW ? 4 : 2, VT = SLOW ? 264 : 528;
    int h = 0, v = 0, div = PH;
    always @(posedge clk2x) div <= (div == DIV - 1) ? 0 : div + 1;
    wire ce2 = div == 0;
    always @(posedge clk2x) if (ce2) begin
        if (h == 767) begin h <= 0; v <= (v == VT - 1) ? 0 : v + 1; end
        else h <= h + 1;
    end
    wire vs_gen = SLOW ? (v == 236 && h >= 224) || v == 237 || v == 238 || (v == 239 && h < 224) : v >= 452 && v < 456;
    wire [7:0] r, g, b;
    wire       hs, vs, hb, vb, ce;
    hng64_vidcdc dut (
        .clk2x(clk2x), .ce_in(ce2),
        .r_in(8'(h)), .g_in(8'(h >> 8)), .b_in(8'(v)),
        .hs_in(h >= 608 && h < 672), .vs_in(vs_gen), .hb_in(h >= 512), .vb_in(v >= (SLOW ? 224 : 448)),
        .clk_vid(clk), .ce_out(ce),
        .r_out(r), .g_out(g), .b_out(b),
        .hs_out(hs), .vs_out(vs), .hb_out(hb), .vb_out(vb)
    );

    int cyc = 0, hs_rise = 0, vs_rise = 0, lines = 0, expect_px = 0, last_ce = 0;
    bit hs_d = 0, hb_d = 1, vs_d = 0, meas = 0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        hs_d <= hs; hb_d <= hb; vs_d <= vs;
        if (ce) begin
            if (last_ce != 0 && cyc - last_ce != CE) ce_bad = ce_bad + 1;
            last_ce = cyc;
        end
        if (vs && !vs_d) begin vs_in_line = cyc - hs_rise; vs_rise = cyc; end
        if (!vs && vs_d) vs_len = cyc - vs_rise;
        if (hs && !hs_d) begin
            hs_period = cyc - hs_rise;
            hs_rise   = cyc;
            lines     = lines + 1;
            if (meas) done <= 1'b1;
            meas = lines == VT + VT / 4;        // a picture line of the second frame
            if (meas) begin npix = 0; expect_px = 0; ordered = 1; end
        end
        if (meas && !hb && hb_d) first_c = cyc - hs_rise;
        if (meas && hb && !hb_d) last_c = cyc - hs_rise;
        if (meas && ce && !hb_d && !hb || meas && !hb && hb_d) begin
            if (npix == 0 || {g[1:0], r} != 10'(expect_px - 1)) begin
                if ({g[1:0], r} != 10'(expect_px)) ordered = 0;
                expect_px = {g[1:0], r} + 1;
                npix = npix + 1;
            end
        end
    end
endmodule

module tb_vidcdc;
    bit clk = 0, clk2x = 0;
    always #4 clk2x = ~clk2x;
    initial begin #4; forever begin clk = 1; #10; clk = 0; #10; end end

    localparam int N = 15;
    int f[N], l[N], n[N], hp[N], vi[N], vl[N], cb[N];
    bit o[N], d[N];
    generate for (genvar i = 0; i < N; i++) begin : g
        cdc_probe #(.PH(i < 5 ? i : i - 5), .SLOW(i >= 5)) p (clk, clk2x, f[i], l[i], n[i], hp[i], vi[i], vl[i], cb[i], o[i], d[i]);
    end endgenerate

    int fails = 0;
    task automatic check(int i, bit ok, string what);
        if (!ok) begin $display("FAIL %s, phase %0d: %s", i < 5 ? "31 kHz" : "15 kHz", i < 5 ? i : i - 5, what); fails++; end
    endtask
    initial begin
        wait (d.and() == 1'b1);
        for (int i = 0; i < N; i++) begin
            automatic int px = i < 5 ? 2 : 4;             // clk_vid clocks a pixel
            check(i, n[i] == 512 && o[i], "not every source pixel once, in order");
            check(i, hp[i] == 768 * px, "a line is not 768 pixels");
            check(i, cb[i] == 0, "pixel enables not evenly apart");
            check(i, f[i] == 160 * px && l[i] == 672 * px, "the picture is not 160 pixels from the HSync");
            check(i, vi[i] == (i < 5 ? 160 : 384) * px, "the VSync is not where it was in its line");
            check(i, vl[i] == (i < 5 ? 4 : 3) * 768 * px, "the VSync's length");
        end
        if (fails) $fatal(1, "vidcdc: FAIL (%0d)", fails); else $display("vidcdc: PASS");
        $finish;
    end
endmodule

`default_nettype wire
