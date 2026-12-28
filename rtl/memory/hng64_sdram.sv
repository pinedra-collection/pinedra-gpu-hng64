// SPDX-License-Identifier: GPL-3.0-or-later
//
// SDRAM: tile VRAM, which the video reads every line and the ARM writes (docs/MEMORY.md). One chip
// through the vendored controller's fixed-priority ports:
//
//   port 0  the video engines' reads   -- the only hard deadline here
//   port 1  the ARM's writes, 32-bit words with byte enables
//   port 2  not used
//
// The controller runs one transaction at a time per port and answers with a 64-bit granule, so
// port 0 keeps the last few granules it fetched: a line walks consecutive tile words, two to a
// granule, so every other tile word is already in hand. Four entries, not one, because the four
// tilemap engines take turns on this port and a single entry is evicted by the next engine
// before its owner comes back to it.
//
// Byte order. The controller's granule is four 16-bit words in ascending address order, packed
// low word first, and the region is stored byte for byte with the even byte in the low lane. A
// big-endian 32-bit word of it is therefore byte-reversed, which `swap32` undoes both ways.
// sim/video_tb and sim/core_tb check it.

module hng64_sdram #(
    parameter logic [25:0] VRAM_BASE = 26'h150_0000
) (
    input  logic        clk,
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
    logic        req0, ack0;
    logic [63:0] dout;
    logic [25:1] addr1;
    logic [15:0] din1;
    logic        wrl1, wrh1, req1, ack1;

    sdram u_sdram (
        .SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
        .SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE),
        .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(SDRAM_CLK),
        .SDRAM_CKE(SDRAM_CKE),
        .init(init), .clk(clk),
        .addr0(addr0), .wrl0(1'b0), .wrh0(1'b0), .din0(16'd0),
        .dout0(dout), .req0(req0), .ack0(ack0),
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
    assign w_ready = !w_busy;

    always_ff @(posedge clk) begin
        if (reset) begin
            req1   <= 1'b0;
            wrl1   <= 1'b0;
            wrh1   <= 1'b0;
            w_busy <= 1'b0;
            w_wait <= 1'b0;
        end else if (!w_busy) begin
            if (w_we) begin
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
    wire [25:0] vbyte = VRAM_BASE + {7'd0, v_addr, 2'b00};
    wire [25:3] vgran = vbyte[25:3];

    localparam int WAYS = 4;

    logic [25:3] have [0:WAYS-1];
    logic        have_v [0:WAYS-1];
    logic [63:0] cache [0:WAYS-1];
    logic  [1:0] fill;                  // next entry to replace, round robin
    logic        busy;
    logic [25:3] pend;
    logic        pend_hi;               // which half of the granule the pending request wants

    // A request is taken into a register and looked up the clock after: from the tilemap
    // arbiter's address through the tag compare into v_data in one clock missed clk2x by 3.1 ns.
    // One request a clock or two; the tilemaps ask for a few dozen words a layer a line.
    logic        rq_v;
    logic [25:3] rq_gran;
    logic        rq_hi;
    // and the lookup's result registered before it is used: from rq_gran through the four tag
    // compares and the way select into v_data it missed clk2x by 0.8 ns
    logic        lk_v, lk_hit, lk_hi;
    logic [25:3] lk_gran;
    logic [63:0] lk_data;

    logic        hit;
    logic [63:0] hit_data;
    always_comb begin
        hit = 1'b0;
        hit_data = 64'd0;
        for (int w = 0; w < WAYS; w++)
            if (have_v[w] && have[w] == rq_gran) begin
                hit = 1'b1;
                hit_data = cache[w];
            end
    end

    assign v_ready = v_rd && !rq_v && !lk_v && !busy;    // one transaction in flight, hit or miss

    always_ff @(posedge clk) begin
        v_valid <= 1'b0;
        if (reset) begin
            req0 <= 1'b0;
            busy <= 1'b0;
            rq_v <= 1'b0;
            lk_v <= 1'b0;
            fill <= 2'd0;
            for (int w = 0; w < WAYS; w++) have_v[w] <= 1'b0;
        end else begin
            if (v_ready) begin
                rq_v    <= 1'b1;
                rq_gran <= vgran;
                rq_hi   <= vbyte[2];
            end
            lk_v <= rq_v;
            if (rq_v) begin
                rq_v    <= 1'b0;
                lk_hit  <= hit;
                lk_data <= hit_data;
                lk_gran <= rq_gran;
                lk_hi   <= rq_hi;
            end
            if (lk_v) begin
                pend    <= lk_gran;
                pend_hi <= lk_hi;
                if (lk_hit) begin
                    v_data  <= swap32(lk_hi ? lk_data[63:32] : lk_data[31:0]);
                    v_valid <= 1'b1;
                end else begin
                    addr0 <= {lk_gran, 2'b00};
                    req0  <= ~req0;
                    busy  <= 1'b1;
                end
            end else if (busy && ack0 == req0) begin
                cache[fill]  <= dout;
                have[fill]   <= pend;
                have_v[fill] <= 1'b1;
                fill         <= fill + 2'd1;
                v_data  <= swap32(pend_hi ? dout[63:32] : dout[31:0]);
                v_valid <= 1'b1;
                busy    <= 1'b0;
            end
        end
    end

endmodule
