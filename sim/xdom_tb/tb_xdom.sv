// SPDX-License-Identifier: GPL-3.0-or-later
//
// rtl/common/hng64_xdom.sv between two clocks with no common period (10 ns and 16.3 ns), both ways.
//
// hng64_xbus: the source counts up at random moments, sometimes several clocks running. What arrives
// may skip values and never goes back, each new value is one the source held, nothing arrives while
// d_hold is 1, and the last value arrives once the source rests.
// hng64_xstream: bursts of sixteen words in consecutive clocks; every word arrives once, in order.
`timescale 1ps/1ps

module tb_xdom;
    logic ca = 0, cb = 0;
    always #5000 ca = ~ca;
    always #8150 cb = ~cb;

    int errors = 0;

    // ---- a value, from A to B and from B to A ----
    logic [15:0] sa = 0, sb = 0, qa, qb, la = 0, lb = 0;
    logic        na, nb, hold = 0;
    hng64_xbus #(.W(16)) u_ab (.s_clk(ca), .s_d(sa), .d_clk(cb), .d_hold(hold), .d_q(qb), .d_new(nb));
    hng64_xbus #(.W(16)) u_ba (.s_clk(cb), .s_d(sb), .d_clk(ca), .d_hold(1'b0), .d_q(qa), .d_new(na));
    int n_ab = 0, n_ba = 0;
    logic rest = 0;
    logic hold_q = 0;
    logic [15:0] qb_q = 0;
    always @(posedge ca) if (!rest && $urandom_range(0, 9) < 3) sa <= sa + 16'd1;
    always @(posedge cb) begin
        if (!rest && $urandom_range(0, 9) < 3) sb <= sb + 16'd1;
        hold   <= $urandom_range(0, 15) == 0 ? ~hold : hold;
        hold_q <= hold;
        qb_q   <= qb;
        if (hold_q && qb != qb_q) begin errors++; $display("xbus: a value arrived while held"); end
        if (nb) begin
            n_ab++;
            if (qb < lb || qb > sa) begin errors++; $display("xbus A to B: %0d after %0d, the source at %0d", qb, lb, sa); end
            lb <= qb;
        end
    end
    always @(posedge ca) if (na) begin
        n_ba++;
        if (qa < la || qa > sb) begin errors++; $display("xbus B to A: %0d after %0d, the source at %0d", qa, la, sb); end
        la <= qa;
    end

    // ---- a stream, from B to A (clk1x's place to the framework's) ----
    logic        s_we = 0, d_we;
    logic [17:0] s_d = 0, d_q, sent = 0, got = 0;
    hng64_xstream #(.W(18)) u_str (.s_clk(cb), .s_we, .s_d, .d_clk(ca), .d_we, .d_q);
    always @(posedge ca) if (d_we) begin
        if (d_q != got) begin errors++; $display("xstream: word %0d, expected %0d", d_q, got); end
        got <= got + 18'd1;
    end

    initial begin
        repeat (200) begin
            repeat (16) begin
                @(posedge cb); s_we <= 1; s_d <= sent; sent <= sent + 18'd1;
            end
            @(posedge cb); s_we <= 0;
            repeat (300) @(posedge cb);
        end
        rest = 1;
        repeat (100) @(posedge cb);
        if (qb != sa) begin errors++; $display("xbus A to B: rests at %0d, the source at %0d", qb, sa); end
        if (qa != sb) begin errors++; $display("xbus B to A: rests at %0d, the source at %0d", qa, sb); end
        if (got != sent) begin errors++; $display("xstream: %0d of %0d words", got, sent); end
        $display("xdom: %0d and %0d values taken of %0d and %0d changes, %0d words of %0d; %0d errors: %s",
                 n_ab, n_ba, sa, sb, got, sent, errors, errors ? "FAIL" : "PASS");
        if (errors != 0) $fatal(1, "xdom");
        $finish;
    end
endmodule
