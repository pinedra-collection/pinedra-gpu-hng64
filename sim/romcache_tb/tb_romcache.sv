// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_romcache alone, for sim/romcache_tb/main.cpp.

module tb_romcache (
    input  logic        clk,
    input  logic        reset,
    input  logic        rq_v,
    input  logic        rq_e,
    input  logic [22:0] rq_a,
    output logic        rq_ready,
    output logic [22:0] m_addr,
    output logic        m_rd,
    input  logic        m_ready,
    input  logic [63:0] m_data,
    input  logic        m_valid,
    output logic [63:0] o_data,
    output logic  [1:0] o_valid
);

    hng64_romcache u_cache (
        .clk(clk), .reset(reset),
        .rq_v(rq_v), .rq_e(rq_e), .rq_a(rq_a), .rq_ready(rq_ready),
        .m_addr(m_addr), .m_rd(m_rd), .m_ready(m_ready), .m_data(m_data), .m_valid(m_valid),
        .o_data(o_data), .o_valid(o_valid), .dbg());

endmodule
