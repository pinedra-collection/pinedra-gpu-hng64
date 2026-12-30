// SPDX-License-Identifier: GPL-3.0-or-later
//
// The framework's colour encoder and its meter on this core's 15 kHz raster: 768 x 264 at 12.5 MHz on a
// 50 MHz clock, where Pinedra's own is 794 x 262.5 on 25. The encoder's settings are worked out from the
// meter's words as MiSTer's main does (Pinedra's doc/FRAMEWORK_INTERFACE.md, section 19.2), so the
// figures it would get from this core are what is tested. A TV's decoder in floating point then finds the
// phase from each line's burst and has to get the bars' colours back within 2% of full scale; the burst has
// to lie between the HSync and the picture at both ends of the position, and the carrier has to keep its
// frequency.

`timescale 1ns/1ps
module yc_probe #(parameter int POS = 0, parameter bit CVBS = 0) (
    input  logic clk,
    output int   lines, b_first, b_last, gap,
    output real  worst, freq,
    output bit   done
);
    localparam real PI = 3.14159265358979, FC = 3579545.0;
    localparam int BAR = 64;                         // eight bars, 64 pixels each
    int h = 0, v = 0, sub = 0, cyc = 0;
    bit fld = 0;
    always_ff @(posedge clk) begin
        cyc <= cyc + 1;
        sub <= (sub == 3) ? 0 : sub + 1;
        if (sub == 3) begin
            h <= (h == 767) ? 0 : h + 1;
            if (h == 767) begin v <= (v == 263) ? 0 : v + 1; if (v == 263) fld <= !fld; end
        end
    end
    wire de = h < 512 && v < 224;
    wire hs = h >= 608 - 2 * POS && h < 672 - 2 * POS;
    wire [31:0] at = 32'(v * 768 + h);
    wire [31:0] v0 = 32'(236 * 768 + 608 - 2 * POS) - (fld ? 32'd384 : 32'd0);
    wire vs = at >= v0 && at < v0 + 3 * 768;
    wire [2:0] bar = 3'(h / BAR);
    wire [7:0] lv = v < 112 ? 8'd255 : 8'd191;       // 100% and 75%
    wire [23:0] rgb = de ? {bar[1] ? 8'd0 : lv, bar[2] ? 8'd0 : lv, bar[0] ? 8'd0 : lv} : 24'd0;

    // main's sums
    logic [287:0] w;
    vid_meter u_meter (.clk, .rst(cyc < 8), .hs, .vs, .de, .f1(fld), .v15k(1'b1), .hdmi_vs(1'b0), .fb_w(12'd512), .fb_h(12'd448),
        .retimed(1'b0), .fill(1'b0), .hold(1'b0), .vmeas(w));
    real         fv = 0.0;
    logic [39:0] inc = 40'd0;
    logic [16:0] burst = 17'd0;
    bit          on = 0;
    logic [23:0] o;
    logic        ohs, ovs, ode, oenc, oph;
    yc_enc #(.HEX("obj_verilator/yc_sin.hex")) dut (.clk, .on, .cvbs(CVBS), .pal(1'b0), .inc, .burst,
        .i_rgb(rgb), .i_hs(hs), .i_vs(vs), .i_de(de), .o_rgb(o), .o_hs(ohs), .o_vs(ovs), .o_de(ode), .o_enc(oenc), .o_ph(oph));

    real th = 0.0, bs = 0.0, bc = 0.0, us = 0.0, uc = 0.0, ys = 0.0, ph = 0.0, y0, c, wn, ms = 0.0;
    int  n = 0, k = 0, edges = 0, e0 = 0, elast = 0, ln = 0, fields = 0;
    bit  pq = 0, vq = 0, dq = 0;
    task automatic colour(int b, int l);
        real y, u, vv, r, g, bl, e, f;
        logic [2:0] bb;
        bb = 3'(b);
        f = l < 112 ? 255.0 : 191.0;
        // the burst is -sin: the line's phase from it, U and V against that
        y = ys / ms; u = 2.0 * (us * $cos(ph) + uc * $sin(ph)) / ms; vv = 2.0 * (uc * $cos(ph) - us * $sin(ph)) / ms;
        if (CVBS) begin y = 2.0 * (y - 64.0); u = 2.0 * u; vv = 2.0 * vv; end
        u = u / 0.75; vv = vv / 0.75;
        bl = y + u / 0.492; r = y + vv / 0.877; g = (y - 0.299 * r - 0.114 * bl) / 0.587;
        e = r - (bb[1] ? 0.0 : f); if (e < 0) e = -e; if (e > worst) worst = e;
        e = g - (bb[2] ? 0.0 : f); if (e < 0) e = -e; if (e > worst) worst = e;
        e = bl - (bb[0] ? 0.0 : f); if (e < 0) e = -e; if (e > worst) worst = e;
    endtask
    always_ff @(posedge clk) begin
        pq <= oph; vq <= vs; dq <= ode;
        if (vs && !vq) begin
            fields = fields + 1;
            if (fields == 8) begin
                fv = 1.0e8 * real'(w[239:208]) / real'(w[175:144]);         // W14 of the video's clocks in W10 of 10 ns
                inc <= 40'(longint'(FC / fv * 1099511627776.0));
                burst <= {7'(int'($floor(fv / FC * 3.7))), 10'(int'($floor(fv / FC * 3.7)) + int'($floor(fv / FC * 9.0)))};
                on <= 1;
            end
        end
        th = th + 2.0 * PI * real'(inc) / 1099511627776.0;
        if (th > 2.0 * PI) th = th - 2.0 * PI;
        // the carrier's frequency from its edges
        if (on && oph && !pq) begin if (edges == 0) e0 = cyc; edges = edges + 1; elast = cyc; end
        c = real'(CVBS ? o[15:8] : o[23:16]) - (CVBS ? 64.0 : 128.0);
        y0 = real'(o[15:8]);
        if (ohs) begin n = 0; bs = 0.0; bc = 0.0; k = 0; ms = 0.0; us = 0.0; uc = 0.0; ys = 0.0; end
        else begin
            if (!ode && k == 0) begin
                if (fields > 10 && (c > 2.0 || c < -2.0)) begin
                    if (n < b_first || b_first == 0) b_first = n;
                    if (n > b_last) b_last = n;
                end
                // weighted as the bars are, or the part of a cycle at its ends turns the phase by up to a degree
                if (n >= int'(burst[16:10]) && n <= int'(burst[9:0])) begin
                    wn = 1.0 - $cos(2.0 * PI * (real'(n - int'(burst[16:10])) + 0.5) / real'(int'(burst[9:0]) - int'(burst[16:10]) + 1));
                    bs = bs + wn * c * $sin(th); bc = bc + wn * c * $cos(th);
                end
            end
            n = n + 1;
        end
        if (ode && !dq) begin
            if (gap == 0 || n - 1 < gap) gap = n - 1;
            ph = $atan2(-bc, -bs);
            k = 1; ms = 0.0; us = 0.0; uc = 0.0; ys = 0.0; n = 0;
            ln = v;
            if (fields > 10) lines = lines + 1;
        end
        // a bar: 196 clocks, 14 cycles of the carrier, from 24 into it, weighted towards the middle
        if (ode && k > 0 && k <= 8) begin
            automatic int q = (dq ? n - 1 : 0) - (k - 1) * BAR * 4;
            if (q >= 24 && q < 24 + 196) begin
                wn = 1.0 - $cos(2.0 * PI * (real'(q - 24) + 0.5) / 196.0);
                us = us + wn * c * $sin(th); uc = uc + wn * c * $cos(th); ys = ys + wn * y0; ms = ms + wn;
            end
            if (q == 24 + 196) begin if (fields > 10) colour(k - 1, ln); k = k + 1; us = 0.0; uc = 0.0; ys = 0.0; ms = 0.0; end
        end
        if (fields == 13 && !done) begin
            freq = real'(edges - 1) / real'(elast - e0) * 50.0e6;
            done <= 1;
        end
    end
endmodule

module tb_yc;
    bit clk = 0;
    always #10 clk = ~clk;
    localparam int N = 4;
    int  l[N], f[N], e[N], g[N];
    real w[N], q[N];
    bit  d[N];
    yc_probe #(.POS(0))              p0 (clk, l[0], f[0], e[0], g[0], w[0], q[0], d[0]);
    yc_probe #(.POS(15))             p1 (clk, l[1], f[1], e[1], g[1], w[1], q[1], d[1]);
    yc_probe #(.POS(-16))            p2 (clk, l[2], f[2], e[2], g[2], w[2], q[2], d[2]);
    yc_probe #(.POS(0), .CVBS(1))    p3 (clk, l[3], f[3], e[3], g[3], w[3], q[3], d[3]);
    string nm[N] = '{"S-Video", "S-Video, 30 right", "S-Video, 32 left", "composite"};
    int fails = 0;
    task automatic check(bit ok, string what);
        if (!ok) begin $display("FAIL %s", what); fails++; end
    endtask
    initial begin
        wait (d.and() == 1'b1);
        for (int i = 0; i < N; i++) begin
            $display("%-18s %4d lines, colours off by %0.2f of 255 at most, burst at clocks %0d to %0d after the HSync, the picture at %0d, carrier %0.1f Hz", nm[i], l[i], w[i], f[i], e[i], g[i], q[i]);
            check(l[i] >= 440, {nm[i], ": lines missing"});
            check(w[i] < 5.1, {nm[i], ": a colour more than 2% off"});
            check(f[i] >= 50 && e[i] <= 179 && e[i] < g[i], {nm[i], ": the burst is not in its place"});
            check(q[i] > 3579545.0 - 30.0 && q[i] < 3579545.0 + 30.0, {nm[i], ": the carrier's frequency"});
        end
        if (fails) $fatal(1, "yc: FAIL (%0d)", fails); else $display("yc: PASS");
        $finish;
    end
endmodule
