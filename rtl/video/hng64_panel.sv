// SPDX-License-Identifier: GPL-3.0-or-later
//
// The ARM's panel: 132 x 70 pixels of RGB565 in DDR3, shown over the finished picture
// (hng64_vtiming says where; docs/HOST_PORT.md, 0x8010). As the Hornet core's, read a row at a time.
//
// The word at CTL is read once a frame, at frame_start: bit 0 the panel is on, bits 27:3 where it
// is. Both hold for the frame. A row is 264 bytes, 33 words, and is read as five reads of eight
// when hng64_vtiming asks for it (`get`), a pass before its line's pixels come through, into the
// half of the store that `bank` names. The ARM writes the copy that the word does not name and
// then changes the word, so nothing read here is being written: the rows of a frame are read
// in its first 80 lines, flipped or not, long before the vblank after which the ARM writes again.
//
// One job at a time, the word or a row; a row asked for while another is being read waits, and
// only the last one asked for is kept. `reset` is the board's: replies still to come are dropped
// (hng64_ddram is idle before the board leaves reset).

module hng64_panel #(
    parameter logic [27:0] CTL = 28'h100_8010   // the word, from the core's DDR3 base
) (
    input  logic        clk,            // clk2x
    input  logic        reset,
    input  logic        frame_start,
    input  logic        get,
    input  logic  [6:0] row,
    input  logic        bank,
    output logic        on,

    // a reader of hng64_ddram's, eight words a read
    output logic [27:0] d_addr,
    output logic        d_rd,
    input  logic        d_ready,
    input  logic        d_valid,
    input  logic [63:0] d_data,

    input  logic  [7:0] col,
    input  logic        sel,            // the bank of col's row
    output logic [15:0] px              // two clocks after col
);

    logic        ctl_pend, row_pend, r_bank;
    logic  [6:0] r_row;
    logic [27:3] base;                  // the panel's first word

    logic        j_act, j_row, j_bank;  // a job: a row, or the word
    logic [27:3] j_a;                   // its next read
    logic  [2:0] j_iss;                 // reads still to ask for
    logic  [5:0] j_beat, j_end;         // words back, and the last one's number

    assign d_rd   = j_act && j_iss != 3'd0;
    assign d_addr = {j_a, 3'b000};

    wire st_we = d_valid && j_act && j_row && !reset;
    logic [63:0] q;
    logic  [1:0] c_q;
    hng64_bram #(.AW(7), .DW(64)) u_rows (
        .a_clk(clk), .a_addr({j_bank, j_beat}), .a_be({8{st_we}}), .a_wdata(d_data), .a_rdata(),
        .b_clk(clk), .b_addr({sel, col[7:2]}), .b_rdata(q));

    always_ff @(posedge clk) begin
        c_q <= col[1:0];
        px  <= q[{c_q, 4'b0000} +: 16];

        if (frame_start) ctl_pend <= 1'b1;
        if (get) begin
            row_pend <= 1'b1;
            r_row    <= row;
            r_bank   <= bank;
        end
        if (!j_act) begin
            j_beat <= 6'd0;
            if (ctl_pend) begin
                ctl_pend <= 1'b0;
                j_act <= 1'b1; j_row <= 1'b0; j_iss <= 3'd1; j_end <= 6'd7;
                j_a   <= CTL[27:3];
            end else if (row_pend) begin
                row_pend <= 1'b0;
                if (on) begin
                    j_act <= 1'b1; j_row <= 1'b1; j_iss <= 3'd5; j_end <= 6'd39;
                    j_bank <= r_bank;
                    j_a    <= base + {13'd0, r_row, 5'd0} + {18'd0, r_row};   // 33 words a row
                end
            end
        end else begin
            if (d_rd && d_ready) begin
                j_iss <= j_iss - 3'd1;
                j_a   <= j_a + 25'd8;
            end
            if (d_valid) begin
                if (!j_row && j_beat == 6'd0) begin
                    on   <= d_data[0];
                    base <= d_data[27:3];
                end
                j_beat <= j_beat + 6'd1;
                if (j_beat == j_end) j_act <= 1'b0;
            end
        end
        if (reset) begin
            ctl_pend <= 1'b0;
            row_pend <= 1'b0;
            j_act    <= 1'b0;
            j_iss    <= 3'd0;
            on       <= 1'b0;
        end
    end

endmodule
