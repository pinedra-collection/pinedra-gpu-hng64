// SPDX-License-Identifier: GPL-3.0-or-later
//
// The tilemap engines' tile ROM reads, through a cache of DDR3 granules.
//
// A granule is 64 bits and holds a piece's word for two rows of its tile, one above the other, so
// the line after an even row's asks for the granules that line read; and a layer drawn small asks
// for one granule many times in a line. A line of roadedge's canyon (frame 2200) asks for up to
// 1,658 granules, 458 of them from DDR3 with the cache (sim/video_tb).
//
// The ROM does not change while the board runs: the ARM writes it under reset, and the cache is
// cleared after every reset.
//
// 512 sets of two ways. A request is taken every clock and looked up in three:
//   - held: answered from the cache (`hq`);
//   - asked for and not yet back (`pend`): answered by the read already on its way;
//   - neither: read from DDR3, and its entry marked `pend` in the way `vic` names, which the reply
//     then fills.
// DDR3's replies go to `mram` in the order they were asked for, and a read's number in that order,
// `seq`, is its address there. Replies leave in the order of the requests: `ord` has, for each,
// whose it is and where its granule is, `hq` or `mram[seq]`. A granule in `mram` is overwritten 512
// reads later; the engines bound what they have outstanding at about 62 each, so a read that
// another request waits on is at most 124 behind that request and 124 ahead of the newest.

module hng64_romcache (
    input  logic        clk,
    input  logic        reset,

    input  logic        rq_v,           // a read of the granule at byte address {rq_a, 3'b000}
    input  logic        rq_e,           // whose
    input  logic [25:3] rq_a,
    output logic        rq_ready,

    output logic [25:3] m_addr,         // DDR3: a request is held until ready, replies in order
    output logic        m_rd,
    input  logic        m_ready,
    input  logic [63:0] m_data,
    input  logic        m_valid,

    output logic [63:0] o_data,         // a reply, for the engine o_valid names
    output logic  [1:0] o_valid,

    output logic [19:0] dbg             // requests taken and replies given, 9 bits each; DDR3's two
);

    localparam int SW = 9;
    // the set folds the whole address in: a tile's pieces differ in bits that are high in the
    // region as the ARM loads it
    function automatic logic [SW-1:0] cidx(input logic [25:3] a);
        cidx = a[11:3] ^ a[20:12] ^ {a[25:21], 4'd0};
    endfunction

    // an entry: {held, pend, a[25:12], the granule, or seq in its low bits while pend}
    logic [79:0] wq0 [0:1], wq [0:1], w_wd [0:1];
    logic [SW-1:0] c_ra, w_wa [0:1];
    logic  [1:0] w_we;
    genvar gw;
    generate
        for (gw = 0; gw < 2; gw++) begin : g_way
            (* ramstyle = "M10K" *) logic [79:0] cram [0:(1 << SW) - 1];
            always_ff @(posedge clk) begin
                wq0[gw] <= cram[c_ra];
                wq[gw]  <= wq0[gw];
                if (w_we[gw]) cram[w_wa[gw]] <= w_wd[gw];
            end
        end
    endgenerate

    logic          clearing;
    logic [SW-1:0] sweep;
    assign rq_ready = !clearing;

    // the request, the RAMs' address, the RAMs' output, the answer
    logic        p0_v, p1_v, p2_v, p3_v, p0_e, p1_e, p2_e, p3_e;
    logic        p3_hit, p3_dup, p3_way;
    logic [25:3] p0_a, p1_a, p2_a, p3_a;
    logic [63:0] p3_d;
    logic  [8:0] p3_seq;
    logic  [8:0] n_seq;                 // DDR3 reads asked for
    logic        vic;                   // the way the next read's entry takes: each in turn
    wire         p3_miss = p3_v && !p3_hit && !p3_dup;

    // the reads the lookup cannot see yet: the one in p3, and the two before it
    logic  [1:0] lm_v;
    logic [25:3] lm_a [0:1];
    logic  [8:0] lm_s [0:1];

    logic  [1:0] m_held, m_pend;
    always_comb
        for (int w = 0; w < 2; w++) begin
            m_held[w] = wq[w][79] && !wq[w][78] && wq[w][77:64] == p2_a[25:12];
            m_pend[w] = wq[w][79] &&  wq[w][78] && wq[w][77:64] == p2_a[25:12];
        end
    wire f_now = p3_miss && p3_a == p2_a;
    wire f_lm0 = lm_v[0] && lm_a[0] == p2_a;
    wire f_lm1 = lm_v[1] && lm_a[1] == p2_a;

    assign c_ra = cidx(p0_a);
    always_ff @(posedge clk) begin
        p0_v <= rq_v && rq_ready && !reset;
        p0_e <= rq_e;
        p0_a <= rq_a;
        p1_v <= p0_v && !reset;
        p1_e <= p0_e;
        p1_a <= p0_a;
        p2_v <= p1_v && !reset;
        p2_e <= p1_e;
        p2_a <= p1_a;
        p3_v <= p2_v && !reset;
        p3_e <= p2_e;
        p3_a <= p2_a;
        p3_d   <= m_held[1] ? wq[1][63:0] : wq[0][63:0];
        p3_hit <= |m_held;
        p3_dup <= |m_pend || f_now || f_lm0 || f_lm1;
        p3_seq <= f_now ? n_seq : f_lm0 ? lm_s[0] : f_lm1 ? lm_s[1] : m_pend[1] ? wq[1][8:0] : wq[0][8:0];

        lm_v    <= {lm_v[0], p3_miss};
        lm_a[0] <= p3_a;
        lm_s[0] <= n_seq;
        lm_a[1] <= lm_a[0];
        lm_s[1] <= lm_s[0];
        if (reset) lm_v <= 2'd0;
    end

    // ---- DDR3's replies ------------------------------------------------------------------------
    logic        fq_v, iq_v;
    wire         m_got = m_valid && fq_v;   // a reply to a read of before the reset is not one
    logic [23:0] fq_d;                  // {way, a}
    logic [22:0] iq_d;
    wire         iq_pop;
    // a read's address twice: to ask DDR3 with, and to file the reply under
    sync_fifo #(.W(23), .DEPTH(128)) u_iq (
        .clk(clk), .rst(reset), .wr(p3_miss), .din(p3_a),
        .pop(iq_pop), .dout(iq_d), .dvalid(iq_v), .count());
    sync_fifo #(.W(24), .DEPTH(128)) u_fq (
        .clk(clk), .rst(reset), .wr(p3_miss), .din({vic, p3_a}),
        .pop(m_got), .dout(fq_d), .dvalid(fq_v), .count());

    (* ramstyle = "M10K" *) logic [63:0] mram [0:511];
    logic  [8:0] n_got;                 // DDR3 replies had
    logic  [8:0] mr_a;
    logic [63:0] mr_q;
    always_ff @(posedge clk) begin
        if (m_got) mram[n_got] <= m_data;
        mr_q <= mram[mr_a];
    end

    // The reply fills its entry; a read marks its own unless a reply wants that way in the same
    // clock, and then nothing waits on that read: the next request for its granule reads it again.
    always_comb begin
        for (int w = 0; w < 2; w++) begin
            w_we[w] = clearing || (m_got && fq_d[23] == 1'(w)) || (p3_miss && vic == 1'(w));
            w_wa[w] = clearing ? sweep : (m_got && fq_d[23] == 1'(w)) ? cidx(fq_d[22:0]) : cidx(p3_a);
            w_wd[w] = clearing ? 80'd0
                    : (m_got && fq_d[23] == 1'(w)) ? {2'b10, fq_d[22:9], m_data}
                    : {2'b11, p3_a[25:12], 55'd0, n_seq};
        end
    end

    // ---- replies in the order of the requests --------------------------------------------------
    logic        ord_v, hq_v;
    logic [10:0] ord_d;                 // {held, whose, seq}
    logic [63:0] hq_d;
    // DDR3 has answered read seq: it is behind n_got by less than half of mram
    wire   [8:0] behind = n_got - ord_d[8:0] - 9'd1;
    wire         take_h = ord_v && ord_d[10] && hq_v;
    wire         take_m = ord_v && !ord_d[10] && !behind[8];
    assign mr_a = ord_d[8:0];

    sync_fifo #(.W(11), .DEPTH(256)) u_ord (
        .clk(clk), .rst(reset), .wr(p3_v), .din({p3_hit, p3_e, p3_dup ? p3_seq : n_seq}),
        .pop(take_h || take_m), .dout(ord_d), .dvalid(ord_v), .count());
    sync_fifo #(.W(64), .DEPTH(128)) u_hq (
        .clk(clk), .rst(reset), .wr(p3_v && p3_hit), .din(p3_d),
        .pop(take_h), .dout(hq_d), .dvalid(hq_v), .count());

    logic  [1:0] t_v;
    logic        t_h;
    logic [63:0] t_d;
    always_ff @(posedge clk) begin
        t_v <= (take_h || take_m) && !reset ? (2'd1 << ord_d[9]) : 2'd0;
        t_h <= take_h;
        t_d <= hq_d;
        o_valid <= reset ? 2'd0 : t_v;
        o_data  <= t_h ? t_d : mr_q;
    end

    // DDR3 is asked from two registers, which take a read while they have room (d_n, a register):
    // DDR3's ready goes to their read pointer and count alone (into a queue's read it would be in
    // front of a RAM)
    logic  [1:0] d_n;
    logic [22:0] d_e [0:1];
    logic        d_rp, d_wp;
    assign iq_pop = iq_v && d_n != 2'd2;
    assign m_rd   = d_n != 2'd0;
    assign m_addr = d_e[d_rp];
    wire         d_pop = m_rd && m_ready;

    logic [8:0] n_rq, n_o;
    assign dbg = {n_rq, n_o, d_n};

    always_ff @(posedge clk) begin
        if (reset) begin
            clearing <= 1'b1;
            sweep    <= '0;
            d_n      <= 2'd0;
            d_rp     <= 1'b0;
            d_wp     <= 1'b0;
            n_rq     <= 9'd0;
            n_o      <= 9'd0;
            n_seq    <= 9'd0;
            n_got    <= 9'd0;
            vic      <= 1'b0;
        end else begin
            if (clearing) begin
                sweep <= sweep + 1'd1;
                if (&sweep) clearing <= 1'b0;
            end
            if (p3_miss) begin
                n_seq <= n_seq + 9'd1;
                vic   <= !vic;
            end
            if (m_got) n_got <= n_got + 9'd1;
            if (iq_pop) begin
                d_e[d_wp] <= iq_d;
                d_wp <= !d_wp;
            end
            if (d_pop) d_rp <= !d_rp;
            d_n <= d_n + 2'(iq_pop) - 2'(d_pop);
            if (rq_v && rq_ready) n_rq <= n_rq + 9'd1;
            if (t_v != 2'd0) n_o <= n_o + 9'd1;
        end
    end

endmodule
