// SPDX-License-Identifier: GPL-3.0-or-later
//
// SDRAM: tile VRAM, which the video reads every line and the ARM writes (docs/MEMORY.md). One chip
// through the vendored controller's fixed-priority ports:
//
//   port 0  the video engines' reads   -- the only hard deadline here
//   port 1  the ARM's writes, 32-bit words with byte enables
//   port 2  not used
//
// The controller answers with a 64-bit granule, the word asked for first, about 16 clocks after the
// request and the rest 4 later; port 0 answers from a cache of granules in block RAM (below).
//
// Byte order. The controller's granule is four 16-bit words in ascending address order, packed
// low word first, and the region is stored byte for byte with the even byte in the low lane. A
// big-endian 32-bit word of it is therefore byte-reversed, which `swap32` undoes both ways.
// sim/video_tb and sim/core_tb check it.

module hng64_sdram #(
    parameter logic [25:0] VRAM_BASE = 26'h150_0000,
    parameter int          SW = 11          // a way of the cache is 2**SW granules (sim/vram_tb: 4)
) (
    input  logic        clk,            // clk2x
    input  logic        clk_ram,        // clk1x, the chip's and its controller's; its edges are clk's
    input  logic        init,           // ~pll_locked: chip initialisation
    input  logic        reset,

    output logic [12:0] SDRAM_A,
    inout  wire  [15:0] SDRAM_DQ,
    output logic        SDRAM_DQML,
    output logic        SDRAM_DQMH,
    output logic  [1:0] SDRAM_BA,
    output logic        SDRAM_nCS,
    output logic        SDRAM_nWE,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_CLK,
    output logic        SDRAM_CKE,

    // tile VRAM, u32 words within the region. The request is held until ready; the reply
    // follows in order, as the video block's ports expect.
    input  logic [16:0] v_addr,
    input  logic        v_rd,
    output logic        v_ready,
    output logic [31:0] v_data,
    output logic        v_valid,

    // the ARM's writes, u32 words within the region
    input  logic [16:0] w_addr,
    input  logic        w_we,
    input  logic  [3:0] w_be,           // w_be[3] = bits 31:24
    input  logic [31:0] w_data,
    output logic        w_ready
);

    function automatic [31:0] swap32(input logic [31:0] v);
        swap32 = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction

    // The controller takes a request on the cycle it notices `ack != req`, which is after the
    // toggle, so the address, the data and the write strobes must be held until it does. Driving
    // them straight from a client that has already moved on gives the wrong address.
    logic [25:1] addr0;
    logic        req0, half0, ack0;
    logic [63:0] dout;
    logic [25:1] addr1;
    logic [15:0] din1;
    logic        wrl1, wrh1, req1, ack1;

    sdram u_sdram (
        .SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
        .SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE),
        .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(SDRAM_CLK),
        .SDRAM_CKE(SDRAM_CKE),
        .init(init), .clk(clk_ram),
        .addr0(addr0), .wrl0(1'b0), .wrh0(1'b0), .din0(16'd0),
        .dout0(dout), .req0(req0), .half0(half0), .ack0(ack0),
        .addr1(addr1), .wrl1(wrl1), .wrh1(wrh1), .din1(din1),
        .dout1(), .req1(req1), .ack1(ack1),
        .addr2(25'd0), .wrl2(1'b0), .wrh2(1'b0), .din2(16'd0),
        .dout2(), .req2(1'b0), .ack2());

    // ---- port 1: the ARM's writes ------------------------------------------------------------------
    // A transaction for each 16-bit half with a byte enabled: the controller writes a word at a time.
    // What is left of the word shifts down a half at a time.
    logic        w_busy, w_wait;        // a word is held; its half is at the controller
    logic        w_half;
    logic [31:0] w_d;
    logic  [3:0] w_b;
    logic [16:0] w_a;

    wire  [25:0] w_byte = VRAM_BASE + {7'd0, w_a, 1'b0, 1'b0};
    // port 0's state, below: nothing is taken while its cache is cleared
    typedef enum logic [1:0] {S_INIT, S_RUN, S_WAIT, S_READ} st_t;
    st_t st;
    // ... and a write is not done until the cache has it (inv_v, below)
    logic        inv_v;
    wire         w_take = w_we && !w_busy && !inv_v && st != S_INIT;
    assign w_ready = !w_busy && !inv_v && st != S_INIT;

    always_ff @(posedge clk) begin
        if (reset) begin
            req1   <= 1'b0;
            wrl1   <= 1'b0;
            wrh1   <= 1'b0;
            w_busy <= 1'b0;
            w_wait <= 1'b0;
        end else if (!w_busy) begin
            if (w_take) begin
                w_a    <= w_addr;
                w_d    <= swap32(w_data);
                w_b    <= {w_be[0], w_be[1], w_be[2], w_be[3]};
                w_half <= 1'b0;
                w_busy <= 1'b1;
            end
        end else if (!w_wait && w_b[1:0] != 2'd0) begin
            addr1  <= {w_byte[25:2], w_half};
            din1   <= w_d[15:0];
            wrl1   <= w_b[0];
            wrh1   <= w_b[1];
            req1   <= ~req1;
            w_wait <= 1'b1;
        end else if (!w_wait || ack1 == req1) begin
            w_wait <= 1'b0;
            wrl1   <= 1'b0;
            wrh1   <= 1'b0;
            w_d    <= w_d >> 16;
            w_b    <= w_b >> 2;
            w_half <= 1'b1;
            if (w_half) w_busy <= 1'b0;
        end
    end

    // ---- port 0: tile VRAM ------------------------------------------------------------------
    // A cache of tile VRAM granules in block RAM answers a read a clock, in order; a granule it
    // does not hold is fetched from the chip. The chip alone gave 210 granules in a line's
    // 3,840 clocks at 125 MHz, and a layer can ask for a word a pixel: roadedge's attract mode
    // leaves a layer stepping eight tiles a pixel along one tile row, 520 reads a line, and its
    // passes took three lines each (roadedge f2200, sim/video_tb).
    //
    // Three ways of 2,048 granules, 12,288 words, each way with its own place for a granule
    // (pmap): granules that meet in one way are apart in the others. An entry is {held, tag, the
    // granule's two words}. A fetch goes in the first way with nothing at its place, else in
    // each way in turn.
    //
    // A granule is in one way at most. A fetch puts it in only after a read missed it, and
    // nothing else puts one in: the ARM's write changes an entry that holds its word and never
    // makes one. That write looks its granule up as a read does (`k`, a probe), then writes the
    // word into the entry it found, or drops that entry if it wrote part of a word. No fetch is
    // put in between the look and the change: a miss ahead of the probe stops it with the reads,
    // and it goes again; a miss behind it is seen after the change. Until the change is made the
    // write is not done and the port takes no other. A fetch waits for a write to its granule to
    // reach the chip, and a granule that a write was taken for while it was being fetched is not
    // kept. A miss is answered when its word is in, and the reads go on while the other half of its
    // granule comes (`fill`): a read of that granule misses, and is answered when it is all there.
    // A granule put in between a write's look and its change can only be another one than the
    // write's; the change may then put it out, which loses nothing. So an entry is what the chip holds, or will when the write in hand is done.
    localparam int NW = 3;
    localparam int TW = 16 - SW;
    localparam int EW = 65 + TW;

    // Way w holds granule g = a[16:1] at pmap(w, g)[SW-1:0], with the rest of pmap as its tag.
    // Each is one-to-one over the 16 bits (sim/vram_tb checks all of them), so a tag and a place
    // are one granule. Way 0: rows 32 apart and maps 16K words apart in different places or
    // columns. Ways 1 and 2: the address folded onto itself by two shifts, which spreads tiles a
    // fixed step apart. roadedge's canyon reads every eighth tile of every eighth row of a map,
    // 135 granules a line that come round every 16 lines (f2060): way 0 has 1/32 of its places
    // for them, and two ways with its index fetched 145 granules a line where these three fetch
    // 16 (sim/core_tb, the median line).
    function automatic logic [15:0] pmap(input logic [1:0] w, input logic [15:0] g);
        logic [15:0] x;
        x = w == 2'd1 ? g ^ (g << 5) : g ^ (g << 4);
        unique case (w)
            2'd0:    pmap = {g[15:11], g[10:0] ^ {1'b0, g[14:13], g[15], 1'b0, g[11], g[12], 4'd0}};
            2'd1:    pmap = x ^ (x >> 7);
            default: pmap = x ^ (x >> 6);
        endcase
    endfunction

    logic [EW-1:0] wq0 [0:NW-1], wq [0:NW-1];   // the RAMs' outputs and their output registers
    logic [SW-1:0] c_ra [0:NW-1], c_wa [0:NW-1];
    logic [EW-1:0] c_wd [0:NW-1];
    logic [NW-1:0] c_we;
    genvar gw;
    generate
        for (gw = 0; gw < NW; gw++) begin : g_way
            (* ramstyle = "M10K" *) logic [EW-1:0] cram [0:(1 << SW) - 1];
            always_ff @(posedge clk) begin
                wq0[gw] <= cram[c_ra[gw]];
                wq[gw]  <= wq0[gw];
                if (c_we[gw]) cram[c_wa[gw]] <= c_wd[gw];
            end
        end
    endgenerate

    logic [SW-1:0] sweep;

    // a read's four stages: the request, the RAMs' address, the RAMs' output, the answer
    logic        p0_v, p1_v, p2_v, p3_miss;
    logic  [1:0] p3_way;
    logic  [1:0] vic;                   // the way the next fetch takes when all three hold one
    logic        p0_k, p1_k, p2_k;      // the write's probe, not a read
    logic [16:0] p0_a, p1_a, p2_a, p3_a;
    // a miss stops the three reads behind it, which go again once its granule is in
    logic  [3:0] rp_v;
    logic [16:0] rp_a [0:3];
    logic        rp_4;                  // four go again: with a probe among them the last would still be
                                        // here when the first missed, and be lost
    logic [16:0] m_a;                   // the word being fetched
    logic  [1:0] m_way;
    logic [63:0] g_data;
    logic        poison;                // a write to the granule was taken while it was fetched
    // the granule whose second half is still coming; put_v: it goes into the cache, the fill's last clock
    logic        fill, put_v;
    logic [16:0] fl_a;
    logic  [1:0] fl_way;
    logic  [2:0] put_q;                 // just put in: a read that looked before that has missed it
    logic        again;                 // the miss is of the granule that is coming
    // inv_v: the write's word is still to go into the cache. It looks for its entry first:
    logic        pr_sent, pr_done;      // the probe is in the stages; it is through them
    logic        pr_hit;
    logic  [1:0] pr_way;
    logic [63:0] pr_e;
    logic        inv_full;              // all four bytes: the entry takes the word
    logic [31:0] inv_d;

    wire         adv   = st == S_RUN;
    wire         in_go = adv && !p3_miss;
    wire         pr_go = in_go && inv_v && !pr_sent && !rp_4;
    wire         in_v  = in_go && (pr_go || rp_v[0] || v_rd);
    wire  [16:0] in_a  = pr_go ? w_a : rp_v[0] ? rp_a[0] : v_addr;
    assign v_ready = v_rd && in_go && !pr_go && !rp_v[0];

    // the granule to fetch: the miss's own on the clock it is seen, m_a's after
    wire  [16:0] f_a    = st == S_RUN ? p3_a : m_a;
    wire         w_now  = w_take && w_addr[16:1] == f_a[16:1];
    wire         w_held = w_busy && w_a[16:1] == f_a[16:1];
    wire  [25:0] fbyte  = VRAM_BASE + {7'd0, f_a, 2'b00};

    // each way's {tag, place} of the read going in, the read being answered, the fetch, the write
    logic [15:0] k0 [0:NW-1], k2 [0:NW-1], km [0:NW-1], kw [0:NW-1];
    always_comb
        for (int w = 0; w < NW; w++) begin
            k0[w] = pmap(2'(w), p0_a[16:1]);
            k2[w] = pmap(2'(w), p2_a[16:1]);
            km[w] = pmap(2'(w), fl_a[16:1]);
            kw[w] = pmap(2'(w), w_a[16:1]);
        end

    // the stage before the answer: which way has the granule
    logic [NW-1:0] hit, held;
    logic [63:0] h_e;
    logic  [1:0] h_w, free_w;
    always_comb begin
        for (int w = 0; w < NW; w++) begin
            held[w] = wq[w][EW-1];
            hit[w]  = wq[w][EW-1] && wq[w][EW-2:64] == k2[w][15:SW];
        end
        h_w    = hit[2] ? 2'd2 : hit[1] ? 2'd1 : 2'd0;
        h_e    = wq[h_w][63:0];
        free_w = !held[0] ? 2'd0 : !held[1] ? 2'd1 : 2'd2;
    end
    wire         wb  = inv_v && pr_done && st != S_INIT && !put_v;
    wire         r0  = p0_v && !p0_k, r1 = p1_v && !p1_k, r2 = p2_v && !p2_k;

    // the reads behind a miss, the oldest first
    logic [16:0] bh [0:2];
    logic  [2:0] bh_v;
    always_comb begin
        bh[0] = r2 ? p2_a : r1 ? p1_a : p0_a;
        bh[1] = (r2 && r1) ? p1_a : p0_a;
        bh[2] = p0_a;
        bh_v  = (3'd1 << (2'(r2) + 2'(r1) + 2'(r0))) - 3'd1;
    end
    // a miss of the granule just put in is not fetched again, which would keep it twice: it looks again
    wire         late = |put_q && p3_a[16:1] == fl_a[16:1] && !poison;

    wire  [63:0] w_e = w_a[0] ? {inv_d, pr_e[31:0]} : {pr_e[63:32], inv_d};
    always_comb
        for (int w = 0; w < NW; w++) begin
            c_ra[w] = k0[w][SW-1:0];
            if (st == S_INIT) begin
                    c_we[w] = 1'b1;
                    c_wa[w] = sweep;
                    c_wd[w] = '0;
            end else if (put_v) begin
                    c_we[w] = fl_way == 2'(w) && !poison;
                    c_wa[w] = km[w][SW-1:0];
                    c_wd[w] = {1'b1, km[w][15:SW], swap32(g_data[63:32]), swap32(g_data[31:0])};
            end else begin
                    c_we[w] = wb && pr_hit && pr_way == 2'(w);
                    c_wa[w] = kw[w][SW-1:0];
                    c_wd[w] = inv_full ? {1'b1, kw[w][15:SW], w_e} : '0;
            end
        end

    always_ff @(posedge clk) begin
        v_valid <= 1'b0;
        p3_miss <= 1'b0;
        if (wb) inv_v <= 1'b0;

        if (adv) begin
            p0_v <= in_v;
            p0_k <= pr_go;
            p0_a <= in_a;
            p1_v <= p0_v;
            p1_k <= p0_k;
            p1_a <= p0_a;
            p2_v <= p1_v;
            p2_k <= p1_k;
            p2_a <= p1_a;
            p3_a <= p2_a;
            p3_way <= &held ? vic : free_w;
            if (pr_go) pr_sent <= 1'b1;
            if (in_go && !pr_go && rp_v[0]) begin
                rp_v    <= {1'b0, rp_v[3:1]};
                rp_a[0] <= rp_a[1];
                rp_a[1] <= rp_a[2];
                rp_a[2] <= rp_a[3];
            end
            if (p2_v && p2_k) begin
                pr_done <= 1'b1;
                pr_hit  <= |hit;
                pr_way  <= h_w;
                pr_e    <= h_e;
            end else if (p2_v) begin
                v_data <= p2_a[0] ? h_e[63:32] : h_e[31:0];
                if (|hit) v_valid <= 1'b1;
                else      p3_miss <= 1'b1;
            end
        end

        if (w_take) begin
            inv_v    <= 1'b1;
            inv_full <= &w_be;
            inv_d    <= w_data;
            pr_sent  <= 1'b0;
            pr_done  <= 1'b0;
        end

        // the granule's other half; dout has the word asked for first
        put_v <= fill && ack0 == req0 && !put_v;
        put_q <= {put_q[1:0], put_v};
        if (fill && !put_v) begin
            g_data <= fl_a[0] ? {dout[31:0], dout[63:32]} : dout;
            if (w_take && w_addr[16:1] == fl_a[16:1]) poison <= 1'b1;
        end
        if (put_v) fill <= 1'b0;
        if (!rp_v[0]) rp_4 <= 1'b0;

        if (reset) begin
            st    <= S_INIT;
            sweep <= '0;
            vic   <= 2'd0;
            req0  <= 1'b0;
            p0_v  <= 1'b0;
            p1_v  <= 1'b0;
            p2_v  <= 1'b0;
            rp_v  <= 4'd0;
            put_q <= 3'd0;
            rp_4  <= 1'b0;
            inv_v <= 1'b0;
            pr_sent <= 1'b0;
            pr_done <= 1'b0;
            v_valid <= 1'b0;
            p3_miss <= 1'b0;
            fill    <= 1'b0;
            put_v   <= 1'b0;
        end else unique case (st)
            S_INIT: begin
                sweep <= sweep + 1'd1;
                if (&sweep) st <= S_RUN;
            end
            S_RUN: if (p3_miss) begin
                // the answer was not this one: put back the reads behind it, the oldest first.
                // The probe is not a read, and goes again by itself.
                m_a   <= p3_a;
                m_way <= p3_way;
                vic   <= vic == 2'd2 ? 2'd0 : vic + 2'd1;
                p0_v  <= 1'b0;
                p1_v  <= 1'b0;
                p2_v  <= 1'b0;
                v_valid <= 1'b0;
                p3_miss <= 1'b0;
                if (late) begin
                    rp_a[0] <= p3_a;
                    rp_a[1] <= bh[0];
                    rp_a[2] <= bh[1];
                    rp_a[3] <= bh[2];
                    rp_v    <= {bh_v, 1'b1};
                    rp_4    <= bh_v[2];
                end else begin
                    rp_a[0:2] <= bh;
                    rp_v    <= {1'b0, bh_v};
                    rp_4    <= 1'b0;
                end
                pr_sent <= 1'b0;
                pr_done <= 1'b0;
                st      <= late ? S_RUN : S_WAIT;
                again   <= fill && p3_a[16:1] == fl_a[16:1];
                if (!w_held && !fill && !late) begin
                    addr0  <= {fbyte[25:2], 1'b0};
                    req0   <= ~req0;
                    poison <= w_now;
                    st     <= S_READ;
                end
            end
            S_WAIT: if (again && !fill && !poison) begin
                v_data  <= swap32(m_a[0] ? g_data[63:32] : g_data[31:0]);
                v_valid <= 1'b1;
                st      <= S_RUN;
            end else if (!w_held && !fill) begin
                addr0  <= {fbyte[25:2], 1'b0};
                req0   <= ~req0;
                poison <= w_now;
                st     <= S_READ;
            end
            S_READ: begin
                if (w_now) poison <= 1'b1;
                if (half0 == req0) begin
                    fl_a    <= m_a;
                    fl_way  <= m_way;
                    v_data  <= swap32(dout[31:0]);
                    v_valid <= 1'b1;
                    fill    <= 1'b1;
                    st      <= S_RUN;
                end
            end
            default: st <= S_INIT;
        endcase
    end

endmodule
