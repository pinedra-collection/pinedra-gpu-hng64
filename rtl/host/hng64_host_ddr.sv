// SPDX-License-Identifier: GPL-3.0-or-later
//
// arm_host's DDR3 master (clk1x) on hng64_ddram (clk2x): its reads through a reader of the arbiter's
// own, a word a read, and its writes into the one write port, ahead of the 3D's.
//
// A request is held in clk1x's registers while clk2x works through it: a burst of n beats is n reads
// asked one a clock, a write is offered until the arbiter takes it. The two clocks are one PLL's and
// clk2x is twice clk1x, so the request and its acknowledgement cross as toggles, as they are.
//
// Replies arrive up to one a clk2x clock and leave one a clk1x clock, through 64 entries in MLAB:
// arm_host has at most 74 beats asked for and not yet taken from its own queues (32 of the ring,
// 32 of a COPY's data, the poll's 10), so at most half of them wait here.
//
// The 3D's writes pass through when arm_host has none. Its own are a few a frame (fences, the head,
// the status words, the input ring).

module hng64_host_ddr (
    input  logic        clk1x,
    input  logic        clk2x,
    input  logic        rst,            // power-up

    // clk1x: arm_host
    input  logic        m_read,
    input  logic        m_write,
    input  logic [31:0] m_addr,
    input  logic [10:0] m_burst,        // 32-bit words, even
    input  logic  [3:0] m_be, m_be_hi,
    input  logic [31:0] m_wdata, m_wdata_hi,
    output logic        m_waitn,
    output logic        m_rvalid,
    output logic [31:0] m_rdata, m_rdata_hi,

    // clk2x: a reader of hng64_ddram, LEN 1
    output logic [27:0] c_addr,
    output logic        c_rd,
    input  logic        c_ready,
    input  logic        c_valid,
    input  logic [63:0] c_data,

    // clk2x: the 3D's writes in, the port's out
    input  logic [28:0] g_addr,
    input  logic [63:0] g_din,
    input  logic  [7:0] g_be,
    input  logic        g_valid,
    output logic        g_ready,
    output logic [28:0] w_addr,
    output logic [63:0] w_din,
    output logic  [7:0] w_be,
    output logic        w_valid,
    output logic        w_free,         // the write is arm_host's
    input  logic        w_ready
);

    // ---- clk1x: the request ---------------------------------------------------------------------------
    logic        pend, rq_t, rq_we;
    logic [24:0] rq_a;
    logic  [4:0] rq_n;                      // beats
    logic [63:0] rq_d;
    logic  [7:0] rq_be;
    logic        ak_t;                      // clk2x

    assign m_waitn = !pend;
    always_ff @(posedge clk1x) begin
        if (pend && ak_t == rq_t) pend <= 1'b0;
        if ((m_read || m_write) && !pend) begin
            pend  <= 1'b1;
            rq_t  <= !rq_t;
            rq_we <= m_write;
            rq_a  <= m_addr[27:3];
            rq_n  <= m_burst[5:1];
            rq_d  <= {m_wdata_hi, m_wdata};
            rq_be <= {m_be_hi, m_be};
        end
        if (rst) begin
            pend <= 1'b0;
            rq_t <= 1'b0;
        end
    end

    // ---- clk2x: reads asked, the write offered ---------------------------------------------------------
    logic        seen, rd_v, wr_v;
    logic [24:0] a;
    logic  [4:0] left;

    assign c_rd   = rd_v;
    assign c_addr = {a, 3'b000};
    always_ff @(posedge clk2x) begin
        if (!rd_v && !wr_v && rq_t != seen) begin
            seen <= rq_t;
            wr_v <= rq_we;
            rd_v <= !rq_we;
            a    <= rq_a;
            left <= rq_n;
        end
        if (rd_v && c_ready) begin
            a    <= a + 25'd1;
            left <= left - 5'd1;
            if (left == 5'd1) begin
                rd_v <= 1'b0;
                ak_t <= seen;
            end
        end
        if (wr_v && w_ready) begin
            wr_v <= 1'b0;
            ak_t <= seen;
        end
        if (rst) begin
            seen <= 1'b0;
            ak_t <= 1'b0;
            rd_v <= 1'b0;
            wr_v <= 1'b0;
        end
    end

    // the request's fields stay as they are until the acknowledgement
    assign w_valid = wr_v || g_valid;
    assign w_free  = wr_v;
    assign w_addr  = wr_v ? {4'b0011, rq_a} : g_addr;
    assign w_din   = wr_v ? rq_d : g_din;
    assign w_be    = wr_v ? rq_be : g_be;
    assign g_ready = w_ready && !wr_v;

    // ---- replies: in on clk2x, out on clk1x ------------------------------------------------------------
    logic  [5:0] wp, wp_q, rp;              // wp clk2x; the others clk1x
    logic [63:0] q;

    hng64_mlab #(.AW(6), .DW(64)) u_rq (.clk(clk2x), .we(c_valid), .waddr(wp), .wdata(c_data),
                                         .raddr(rp), .rdata(q));
    always_ff @(posedge clk2x)
        if (rst) wp <= 6'd0;
        else if (c_valid) wp <= wp + 6'd1;

    // wp is taken a clk1x clock late, so an entry is read a clock or more after it was written
    always_ff @(posedge clk1x) begin
        wp_q     <= wp;
        m_rvalid <= wp_q != rp;
        if (wp_q != rp) begin
            {m_rdata_hi, m_rdata} <= q;
            rp <= rp + 6'd1;
        end
        if (rst) begin
            wp_q     <= 6'd0;
            rp       <= 6'd0;
            m_rvalid <= 1'b0;
        end
    end

endmodule
