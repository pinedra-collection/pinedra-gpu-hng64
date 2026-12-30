// SPDX-License-Identifier: GPL-3.0-or-later
//
// The 3D's DDR3 traffic between its own clock (clk3d) and the arbiter's (clk2x, hng64_ddram).
//
// ONE COMMAND QUEUE, IN ORDER. The render buffer writes lines back and reads them again, and the
// texture copy writes what the texture cache later reads, so a read must not overtake a write
// made before it. Every command - the vertex, texture and depth reads and the writes - goes
// through one FIFO; on clk2x its head is offered to the matching arbiter port and taken only when
// that port takes it, and the arbiter issues what it takes in the order it takes it.
//
// Replies come back through a FIFO a read client. Each client may have at most RD reads
// outstanding (asked and not yet handed back), so its reply FIFO never overflows. A read is one word
// for the vertices, a burst of four for the textures and of eight for the depth (hng64_ddram's LEN).
//
// `idle` (clk3d) is set when every command written has been taken by the arbiter: a count of the
// port's takes crosses back in Gray code. It is a register, made with this clock's take counted. (The queue's own count drops as words are fetched to its
// read side, before the arbiter has them.)

module hng64_3d_bridge #(
    parameter int CA = 6,                   // command queue, 2^CA
    parameter int RA = 7                    // a reply queue, 2^RA; also the reads a client may have out
) (
    input  logic        clk3d,
    input  logic        rst3d,
    input  logic        clk2x,
    input  logic        rst2x,

    // clk3d: the 3D's ports
    input  logic        v_rd, t_rd, z_rd,
    output logic        v_ready, t_ready, z_ready,
    input  logic [27:0] v_addr, t_addr, z_addr,
    output logic        v_valid, t_valid, z_valid,
    output logic [63:0] v_data, t_data, z_data,
    input  logic        w_valid,
    output logic        w_ready,
    input  logic [27:0] w_addr,
    input  logic [63:0] w_data,
    input  logic  [7:0] w_be,
    input  logic        w_urgent,
    output logic        idle,

    // clk2x: hng64_ddram's ports
    output logic [27:0] dv_addr, dt_addr, dz_addr,
    output logic        dv_rd, dt_rd, dz_rd,
    input  logic        dv_ready, dt_ready, dz_ready,
    input  logic        dv_valid, dt_valid, dz_valid,
    input  logic [63:0] d_data,
    output logic [27:0] dw_addr,
    output logic [63:0] dw_data,
    output logic  [7:0] dw_be,
    output logic        dw_valid,
    output logic        dw_urgent,
    input  logic        dw_ready
);

    localparam logic [1:0] K_V = 2'd0, K_T = 2'd1, K_Z = 2'd2, K_W = 2'd3;

    // ---- clk3d: one command a clock, the four sources in turn ------------------------------------------
    // WHO MAY BE TAKEN IS A REGISTER. `grant` names the one client whose command this clock takes if it has
    // one; it is chosen the clock before, in turn among the clients left waiting, and stays on the client
    // last taken while nobody else waits, so a stream of one client's commands goes a clock each. Each
    // ready is then that register and the command register's ready, and no client's request reaches
    // another's ready. Chosen in the clock it was used, from a client's request through the pick into the
    // others' readies, it missed clk3d in 2c7dd87 seed 4 (0.02 ns), 3440bae seed 3 (0.053), 8183158 seed 3
    // (0.022) and was the worst path of d363cc6 seed 4 (+0.023, from the texture block's state through the
    // write's ready into the render buffer's count). A command is still accepted when it is taken, one a
    // clock, so the order the clients see is the order in the queue.
    logic [RA:0] cr_v, cr_t, cr_z;          // reads out, a client
    logic  [1:0] last;
    logic        cq_wready, cm_v, cm_ready;
    logic [101:0] cm_d;
    logic  [3:0] grant, grant_n;

    // The vertex read goes through two registers of its own, a queue of two: its ready is the second
    // empty and its request is the first full. Nothing writes what these reads read, so their order
    // against the other clients' is free.
    logic        s_v0, s_v1;
    logic [27:0] s_a0, s_a1;
    wire         take_v;
    wire         push_v = v_rd && !s_v1;

    // Whether each client may have another read out, in a register: what the count will be, from compares
    // of the count as it is, chosen by this clock's take and reply.
    logic        ok_v = 1'b1, ok_t = 1'b1, ok_z = 1'b1;
    function automatic logic ok_next(input logic [RA:0] cr, input logic tk, input logic rp,
                                     input logic [RA:0] lim, input logic [RA:0] n);
        return tk ? (rp ? cr <= lim - n + (RA+1)'(1) : cr <= lim - n) : (rp ? cr <= lim + (RA+1)'(1) : cr <= lim);
    endfunction
    localparam logic [RA:0] LIM_V = (RA+1)'((1 << RA) - 1);
    localparam logic [RA:0] LIM_T = (RA+1)'((1 << RA) - 4);
    localparam logic [RA:0] LIM_Z = (RA+1)'((1 << RA) - 8);

    logic r_v_ok, r_t_ok, r_z_ok;
    wire  [3:0] vld  = {w_valid, z_rd, t_rd, s_v0};
    wire  [3:0] okc  = {1'b1, ok_z, ok_t, ok_v};
    wire  [3:0] rdy  = grant & okc & {4{cm_ready}};
    wire  [3:0] tk   = rdy & vld;
    wire        take = |tk;
    wire        ok_v_n = ok_next(cr_v, tk[K_V], r_v_ok, LIM_V, (RA+1)'(1));
    wire        ok_t_n = ok_next(cr_t, tk[K_T], r_t_ok, LIM_T, (RA+1)'(4));
    wire        ok_z_n = ok_next(cr_z, tk[K_Z], r_z_ok, LIM_Z, (RA+1)'(8));
    wire  [3:0] okn  = {1'b1, ok_z_n, ok_t_n, ok_v_n};
    // still waiting after this clock: the client taken now is left out, its next request not known yet
    wire  [3:0] rem  = vld & ~tk & okn;
    logic       found;
    always_comb begin
        grant_n = (take ? tk : grant) & okn;
        found   = 1'b0;
        for (int k = 1; k <= 4; k++) begin
            logic [1:0] i;
            i = last + 2'(k);
            if (!found && rem[i]) begin
                grant_n = 4'b0001 << i;
                found   = 1'b1;
            end
        end
    end

    assign take_v  = tk[K_V];
    assign v_ready = !s_v1;
    always_ff @(posedge clk3d) begin
        if (rst3d) begin
            s_v0 <= 1'b0;
            s_v1 <= 1'b0;
        end else if (take_v) begin
            s_v0 <= s_v1 || push_v;
            s_v1 <= 1'b0;
        end else if (!s_v0) s_v0 <= push_v;
        else if (!s_v1) s_v1 <= push_v;
        if (take_v) s_a0 <= s_v1 ? s_a1 : v_addr;
        else if (!s_v0) s_a0 <= v_addr;
        if (!s_v1) s_a1 <= v_addr;
    end
    assign t_ready = rdy[K_T];
    assign z_ready = rdy[K_Z];
    assign w_ready = rdy[K_W];

    wire  [1:0] g_k    = {grant[K_W] | grant[K_Z], grant[K_W] | grant[K_T]};
    wire [27:0] c_addr = grant[K_V] ? s_a0 : grant[K_T] ? t_addr : grant[K_Z] ? z_addr : w_addr;

    // The command in a register ahead of its queue: from a client's count through the pick into the
    // queue's RAM it missed clk3d by 0.20 ns (83ae5bf seed 4).
    assign cm_ready = !cm_v || cq_wready;
    always_ff @(posedge clk3d) begin
        if (rst3d) cm_v <= 1'b0;
        else if (cm_ready) cm_v <= take;
        if (cm_ready) cm_d <= {g_k, c_addr, w_data, w_be};
    end

    // replies, popped as they arrive (the 3D's read ports take a word a clock without a ready)
    assign v_valid = r_v_ok;
    assign t_valid = r_t_ok;
    assign z_valid = r_z_ok;

    always_ff @(posedge clk3d) begin
        if (rst3d) begin
            last  <= 2'd3;
            grant <= 4'b0000;
            cr_v <= '0;
            cr_t <= '0;
            cr_z <= '0;
            ok_v <= 1'b1;
            ok_t <= 1'b1;
            ok_z <= 1'b1;
        end else begin
            ok_v  <= ok_v_n;
            ok_t  <= ok_t_n;
            ok_z  <= ok_z_n;
            grant <= grant_n;
            if (take) last <= {tk[K_W] | tk[K_Z], tk[K_W] | tk[K_T]};
            cr_v <= cr_v + (RA+1)'(take_v) - (RA+1)'(r_v_ok);
            cr_t <= cr_t + (RA+1)'({tk[K_T], 2'b00}) - (RA+1)'(r_t_ok);
            cr_z <= cr_z + (RA+1)'({tk[K_Z], 3'b000}) - (RA+1)'(r_z_ok);
        end
    end

    // commands written, and the port's takes (clk2x, below) as clk3d sees them
    logic [7:0] n_wr, tk_b, tk_g, tk_3a, tk_3b;
    always_ff @(posedge clk3d) begin
        tk_3a <= tk_g;
        tk_3b <= tk_3a;
        if (rst3d) n_wr <= '0;
        else if (take) n_wr <= n_wr + 8'd1;
    end
    function automatic logic [7:0] ungray(input logic [7:0] g);
        logic [7:0] v;
        v[7] = g[7];
        for (int i = 6; i >= 0; i--) v[i] = v[i + 1] ^ g[i];
        return v;
    endfunction
    // registered: from tk_3b through the compare into the frame sequencer's states it missed clk3d by
    // 0.43 ns (d1719a3 seed 2). A take this clock is in it, so it is never set with a command uncounted.
    always_ff @(posedge clk3d)
        idle <= 8'(n_wr + 8'(take)) == ungray(tk_3b) && !(v_rd || s_v1 || (s_v0 && !take_v));

`ifdef VERILATOR
    always_ff @(posedge clk3d)
        if (!rst3d && (ok_v != (cr_v <= LIM_V) || ok_t != (cr_t <= LIM_T) || ok_z != (cr_z <= LIM_Z))) begin
            $display("hng64_3d_bridge: a read limit's register differs from its count");
            $stop;
        end else if (!rst3d && (grant & (grant - 4'd1)) != 4'd0) begin
            $display("hng64_3d_bridge: more than one client granted");
            $stop;
        end
`endif

    // ---- the queues -----------------------------------------------------------------------------------
    logic         cq_rvalid, cq_rready;
    logic [101:0] cq_rdata;

    hng64_afifo #(.DW(102), .AW(CA)) u_cmd (
        .wclk(clk3d), .wrst(rst3d), .w_valid(cm_v), .w_ready(cq_wready),
        .w_data(cm_d), .w_count(),
        .rclk(clk2x), .rrst(rst2x), .r_valid(cq_rvalid), .r_ready(cq_rready), .r_data(cq_rdata));

    hng64_afifo #(.DW(64), .AW(RA)) u_rv (
        .wclk(clk2x), .wrst(rst2x), .w_valid(dv_valid), .w_ready(), .w_data(d_data), .w_count(),
        .rclk(clk3d), .rrst(rst3d), .r_valid(r_v_ok), .r_ready(1'b1), .r_data(v_data));
    hng64_afifo #(.DW(64), .AW(RA)) u_rt (
        .wclk(clk2x), .wrst(rst2x), .w_valid(dt_valid), .w_ready(), .w_data(d_data), .w_count(),
        .rclk(clk3d), .rrst(rst3d), .r_valid(r_t_ok), .r_ready(1'b1), .r_data(t_data));
    hng64_afifo #(.DW(64), .AW(RA)) u_rz (
        .wclk(clk2x), .wrst(rst2x), .w_valid(dz_valid), .w_ready(), .w_data(d_data), .w_count(),
        .rclk(clk3d), .rrst(rst3d), .r_valid(r_z_ok), .r_ready(1'b1), .r_data(z_data));

    // ---- clk2x: the head to its port ------------------------------------------------------------------
    // Through a skid register: the queue pops while the skid is empty, and a head the port does not
    // take that clock waits in it. The port's ready reaches only sk_v (into the queue's pop and its
    // head it missed clk2x by 0.44 ns); the skid's fields load whenever it is empty.
    logic         sk_v;
    logic [101:0] sk_d;
    wire  [101:0] hd = sk_v ? sk_d : cq_rdata;
    wire          hv = sk_v || cq_rvalid;
    wire    [1:0] hk = hd[101:100];
    assign dv_addr  = hd[99:72];
    assign dt_addr  = hd[99:72];
    assign dz_addr  = hd[99:72];
    assign dw_addr  = hd[99:72];
    assign dw_data  = hd[71:8];
    assign dw_be    = hd[7:0];
    assign dv_rd    = hv && hk == K_V;
    assign dt_rd    = hv && hk == K_T;
    assign dz_rd    = hv && hk == K_Z;
    assign dw_valid = hv && hk == K_W;
    wire taken = (hk == K_V && dv_ready) || (hk == K_T && dt_ready) ||
                 (hk == K_Z && dz_ready) || (hk == K_W && dw_ready);
    assign cq_rready = !sk_v;

    // takes are counted a clock late (tk_inc): from the skid through the port's ready into the
    // count's 16 bits it missed clk2x by 0.78 ns (3f20971)
    logic tk_inc;
    always_ff @(posedge clk2x) begin
        if (rst2x) begin
            sk_v   <= 1'b0;
            tk_inc <= 1'b0;
            tk_b   <= '0;
            tk_g   <= '0;
        end else begin
            sk_v   <= hv && !taken;
            tk_inc <= hv && taken;
            if (tk_inc) begin
                tk_b <= tk_b + 8'd1;
                tk_g <= (tk_b + 8'd1) ^ ((tk_b + 8'd1) >> 1);
            end
        end
        if (!sk_v) sk_d <= cq_rdata;
    end

    // Kept as registers: Quartus made this chain and the arbiter's h_urg one M10K shift register
    // with sys's video delay, its slow output then in front of every DDR3 client's ready (0.45 ns
    // over clk2x into the sprite's rq_head, 00a9080).
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *) logic urg1, urg2;
    always_ff @(posedge clk2x) begin
        urg1 <= w_urgent;
        urg2 <= urg1;
    end
    assign dw_urgent = urg2;

endmodule
