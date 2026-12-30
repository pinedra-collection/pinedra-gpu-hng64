// SPDX-License-Identifier: GPL-3.0-or-later
//
// Between two clocks that have nothing to do with each other: the framework's 100 MHz and the
// core's own (HyperNG64.sv). Both go by a request and its answer, each a level through three
// flip-flops into the other clock; the value stands in `held` from before the request until after
// the answer, so it is taken while it stands still. The clocks' pairs are cut in HyperNG64.sdc.

// A value that changes now and then: whenever s_d differs from what was sent last it is sent
// again, the newest each time. Changes closer together than a round (some six clocks of each side)
// arrive as one. Nothing is taken while d_hold is 1.
module hng64_xbus #(
    parameter int           W    = 8,
    parameter logic [W-1:0] INIT = '0
) (
    input  logic         s_clk,
    input  logic [W-1:0] s_d,
    input  logic         d_clk,
    input  logic         d_hold,
    output logic [W-1:0] d_q   = INIT,
    output logic         d_new = 1'b0       // a clock's pulse: d_q is new
);
    logic [W-1:0] held = INIT;
    logic         req = 1'b0, ack = 1'b0;
    logic   [2:0] req_s = 3'd0, ack_s = 3'd0;
    always_ff @(posedge s_clk) begin
        ack_s <= {ack_s[1:0], ack};
        if (req == ack_s[2] && s_d != held) begin
            held <= s_d;
            req  <= ~req;
        end
    end
    always_ff @(posedge d_clk) begin
        req_s <= {req_s[1:0], req};
        d_new <= 1'b0;
        if (req_s[2] != ack && !d_hold) begin
            d_q   <= held;
            ack   <= req_s[2];
            d_new <= 1'b1;
        end
    end
endmodule

// Words written one after another, each of them delivered: up to 32 wait in a queue on the
// writer's side. (arm_host writes a program's OSD lines sixteen characters at a time, a poll apart.)
module hng64_xstream #(
    parameter int W = 18
) (
    input  logic         s_clk,
    input  logic         s_we,
    input  logic [W-1:0] s_d,
    input  logic         d_clk,
    output logic         d_we = 1'b0,
    output logic [W-1:0] d_q
);
    logic   [4:0] wp = 5'd0, rp = 5'd0;
    logic   [5:0] n = 6'd0;
    logic [W-1:0] q, held;
    logic         req = 1'b0, ack = 1'b0;
    logic   [2:0] req_s = 3'd0, ack_s = 3'd0;
    hng64_mlab #(.AW(5), .DW(W)) u_mem (.clk(s_clk), .we(s_we), .waddr(wp), .wdata(s_d), .raddr(rp), .rdata(q));
    wire send = n != 6'd0 && req == ack_s[2];
    always_ff @(posedge s_clk) begin
        ack_s <= {ack_s[1:0], ack};
        if (s_we) wp <= wp + 5'd1;
        if (send) begin
            held <= q;
            rp   <= rp + 5'd1;
            req  <= ~req;
        end
        n <= n + 6'(s_we) - 6'(send);
    end
    always_ff @(posedge d_clk) begin
        req_s <= {req_s[1:0], req};
        d_we  <= 1'b0;
        if (req_s[2] != ack) begin
            d_q  <= held;
            ack  <= req_s[2];
            d_we <= 1'b1;
        end
    end
endmodule
