// SPDX-License-Identifier: GPL-3.0-or-later
//
// hng64_sdram with the chip model, for sim/vram_tb/main.cpp: one with the cache at its size, and
// one with ways of 16 granules, where every read finds its place taken. `full` picks which one the
// ports are.

module tb_vram (
    input  logic        clk,
    input  logic        clk_ram,        // half of clk
    input  logic        reset,
    input  logic        full,
    input  logic [16:0] v_addr,
    input  logic        v_rd,
    output logic        v_ready,
    output logic [31:0] v_data,
    output logic        v_valid,
    input  logic [16:0] w_addr,
    input  logic        w_we,
    input  logic  [3:0] w_be,
    input  logic [31:0] w_data,
    output logic        w_ready,
    output logic        maps_ok         // each way's pmap is one-to-one, in both
);

    logic  [1:0] o_ready, o_valid, o_wready;
    logic [31:0] o_data [0:1];

    genvar g;
    generate
        for (g = 0; g < 2; g++) begin : g_dut
            wire  [15:0] SDRAM_DQ;
            wire  [12:0] SDRAM_A;
            wire   [1:0] SDRAM_BA;
            wire         SDRAM_DQML, SDRAM_DQMH, SDRAM_nCS, SDRAM_nWE, SDRAM_nRAS, SDRAM_nCAS;
            wire         SDRAM_CLK, SDRAM_CKE;
            wire         mine = full == 1'(g);

            hng64_sdram #(.SW(g == 1 ? 11 : 4)) u_sdram (
                .clk(clk), .clk_ram(clk_ram), .init(reset), .reset(reset),
                .SDRAM_A(SDRAM_A), .SDRAM_DQ(SDRAM_DQ), .SDRAM_DQML(SDRAM_DQML),
                .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS),
                .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS),
                .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE),
                .v_addr(v_addr), .v_rd(v_rd && mine), .v_ready(o_ready[g]), .v_data(o_data[g]),
                .v_valid(o_valid[g]),
                .w_addr(w_addr), .w_we(w_we && mine), .w_be(w_be), .w_data(w_data),
                .w_ready(o_wready[g]));

            sdram_chip_model_wide #(.MB(32)) u_chip (
                .clk(clk_ram), .SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
                .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS),
                .SDRAM_nCAS(SDRAM_nCAS));

            // every granule to its own {tag, place}, in each way
            logic        seen [0:65535];
            logic        ok;
            initial begin
                ok = 1'b1;
                for (int w = 0; w < 3; w++) begin
                    for (int i = 0; i < 65536; i++) seen[i] = 1'b0;
                    for (int i = 0; i < 65536; i++) begin
                        if (seen[u_sdram.pmap(2'(w), 16'(i))]) ok = 1'b0;
                        seen[u_sdram.pmap(2'(w), 16'(i))] = 1'b1;
                    end
                end
            end
        end
    endgenerate

    assign v_ready = o_ready[full];
    assign v_valid = o_valid[full];
    assign v_data  = o_data[full];
    assign w_ready = o_wready[full];
    assign maps_ok = g_dut[0].ok && g_dut[1].ok;

endmodule
