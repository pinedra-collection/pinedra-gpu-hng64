// SPDX-License-Identifier: GPL-3.0-or-later
//
// sim/core_tb's command feeder, in the ring reader's place (rtl/host/arm_host.sv, checked by
// sim/host_tb): a file of ring commands is executed as it comes in. The bytes are the ring's 32-bit
// words, low byte first (docs/HOST_PORT.md): NOP, WRITE, LINE and VBLANK.

module hng64_host_file (
    input  logic        clk,
    input  logic        reset,

    input  logic        ioctl_download,
    input  logic        ioctl_wr,
    input  logic  [7:0] ioctl_dout,
    output logic        ioctl_wait,

    output logic        hw_valid,
    input  logic        hw_ready,
    output logic  [3:0] hw_sel,
    output logic [21:0] hw_addr,
    output logic  [3:0] hw_be,
    output logic [31:0] hw_wdata,

    output logic        ev_valid,
    input  logic        ev_ready,
    output logic        ev_vblank,
    output logic        ev_clear,
    output logic [15:0] ev_frame,
    output logic  [8:0] ev_line
);

    localparam logic [7:0] OP_WRITE = 8'h81, OP_LINE = 8'h83, OP_VBLANK = 8'h84;

    logic [23:0] sh;
    logic  [1:0] nb;
    logic  [1:0] pi;                        // the word next in: 0 the header
    logic  [7:0] op, a;
    wire  [31:0] w     = {ioctl_dout, sh};
    wire         w_in  = ioctl_download && ioctl_wr && nb == 2'd3;

    // the parameters are held apart from sh, so up to three bytes may still come in after the wait
    assign ioctl_wait = hw_valid || ev_valid;

    always_ff @(posedge clk) begin
        if (hw_ready) hw_valid <= 1'b0;
        if (ev_ready) ev_valid <= 1'b0;
        if (ioctl_download && ioctl_wr) begin
            sh <= {ioctl_dout, sh[23:8]};
            nb <= nb + 2'd1;
        end
        if (w_in) begin
            case (pi)
                2'd0: begin
                    {op, a} <= w[31:16];
                    if (w[31:24] == OP_WRITE || w[31:24] == OP_LINE || w[31:24] == OP_VBLANK) pi <= 2'd1;
                end
                2'd1: begin
                    pi <= (op == OP_WRITE) ? 2'd2 : 2'd0;
                    {hw_sel, hw_be} <= a;
                    hw_addr   <= w[23:2];
                    ev_valid  <= op != OP_WRITE;
                    ev_vblank <= op == OP_VBLANK;
                    ev_clear  <= a[0];
                    ev_frame  <= (op == OP_VBLANK) ? w[15:0] : w[31:16];
                    ev_line   <= w[8:0];
                end
                default: begin
                    pi       <= 2'd0;
                    hw_wdata <= w;
                    hw_valid <= 1'b1;
                end
            endcase
        end
        if (reset || !ioctl_download) begin
            nb <= 2'd0;
            pi <= 2'd0;
        end
        if (reset) begin
            hw_valid <= 1'b0;
            ev_valid <= 1'b0;
        end
    end

endmodule
