// SPDX-License-Identifier: GPL-3.0-or-later
//
// The geometry: two microcoded engines in a pipeline (docs/PERF.md), and the link between.
//   u_front  the display list, the matrices, the vertex ROM, the culls, the lighting, the clipper
//   u_back   per polygon: 1/w and the screen values of its vertices, the fan, each triangle's setup
// The front sends a polygon as words through a 512-word FIFO (PUT, PUTA; the back's GET, GETA): the
// vertex count, the attributes in two words, then w, x, y, z, u, v, light a vertex. The back runs a
// loop from its init on; it is idle when it waits for a polygon's first word.
//
// Both are hng64_geo_engine, the instruction set of scripts/geo_engine.py, which defines and
// simulates it (sim/geo_tb checks this against it); FRONT takes out what a side does not use. The
// microcode is scripts/geo_ucode.py's (hng64_geo_front.hex, hng64_geo_back.hex, hng64_geo_ucode_pkg.sv).
//
// The engine's pipeline, one instruction a clock:
//   F  the microcode ROM is read at `fetch`: the branch target, or the next address
//   D  the instruction; the register file's reads (copies A and B of a 512 x 48 RAM, read every
//      clock so a held instruction sees writes made while it waited)
//   E  operands (forwarded from M and W), the ALU, branches (resolved here, the fetch redirected
//      the clock after: two instructions dropped), the multiplier
//   M  the accumulator (MUL MAC MSB LDA ADA ADAV ASHL), and every register write
// The multi-cycle ops hold E: LDX STX TRSQ TRCP DL a clock more (copy X of the register file
// serves the indexed reads); SHLV LOG2 NORM three; MIN MAX two; SHLI SHRI NEG ABS SEXT16 WRAP one; LDA
// ADA ADAV one; VRD VRDS GET GETA until their word is there; DIVR until the divide DIV started is
// done (the quotient's bits and three clocks from it). EMIT starts the copy of the setup record (22
// words, 24 clocks) out through copy X and goes on; LDX, STX and the next EMIT wait for it. An
// accumulator branch or DIV straight after an accumulator op waits a clock. The accumulator stores (ST
// STF STV STVW STLO) go in a clock to the store unit beside E, whose result is M's three clocks after;
// what reads or writes it waits for that, LDX STX EMIT for every store in the unit, and an op writing
// through M on that clock one more.

`default_nettype none

module hng64_geo (
    input  wire          clk,
    input  wire          reset,             // synchronous
    input  wire          io_start,          // one clock: run from io_entry
    input  wire  [1:0]   io_entry,          // 0 init, 1 clear, 2 upload
    input  wire          io_samsho,         // written into the microcode's registers at init
    input  wire  [23:0]  io_vlen,
    output wire          io_busy,
    output wire  [7:0]   io_dlAddr,         // the display list, data the clock after
    input  wire  [15:0]  io_dlData,
    input  wire  [7:0]   io_wrap_0,  io_wrap_1,  io_wrap_2,  io_wrap_3,
    input  wire  [7:0]   io_wrap_4,  io_wrap_5,  io_wrap_6,  io_wrap_7,
    input  wire  [7:0]   io_wrap_8,  io_wrap_9,  io_wrap_10, io_wrap_11,
    input  wire  [7:0]   io_wrap_12, io_wrap_13, io_wrap_14, io_wrap_15,
    input  wire  [7:0]   io_wrap_16, io_wrap_17, io_wrap_18, io_wrap_19,
    input  wire  [7:0]   io_wrap_20, io_wrap_21, io_wrap_22, io_wrap_23,
    input  wire  [7:0]   io_wrap_24, io_wrap_25, io_wrap_26, io_wrap_27,
    input  wire  [7:0]   io_wrap_28, io_wrap_29, io_wrap_30, io_wrap_31,
    input  wire  [27:0]  io_vBase,          // the vertex ROM's byte offset in DDR3
    output wire          io_vRd_valid,      // hng64_ddram's client port
    input  wire          io_vRd_ready,
    output wire  [27:0]  io_vRd_payload,
    input  wire          io_vData_valid,
    input  wire  [63:0]  io_vData_payload,
    output wire          io_tri_valid,      // the setup record (geo_engine.setup_record)
    input  wire          io_tri_ready,
    output wire  [23:0]  io_tri_payload_v_0_0, io_tri_payload_v_0_1,
    output wire  [23:0]  io_tri_payload_v_1_0, io_tri_payload_v_1_1,
    output wire  [23:0]  io_tri_payload_v_2_0, io_tri_payload_v_2_1,
    output wire          io_tri_payload_neg,
    output wire  [29:0]  io_tri_payload_p0_v_0,
    output wire  [33:0]  io_tri_payload_p0_v_1,
    output wire  [23:0]  io_tri_payload_p0_v_2,
    output wire  [31:0]  io_tri_payload_p0_v_3,
    output wire  [31:0]  io_tri_payload_p0_v_4,
    output wire  [41:0]  io_tri_payload_dx_v_0,
    output wire  [45:0]  io_tri_payload_dx_v_1,
    output wire  [35:0]  io_tri_payload_dx_v_2,
    output wire  [43:0]  io_tri_payload_dx_v_3,
    output wire  [43:0]  io_tri_payload_dx_v_4,
    output wire  [41:0]  io_tri_payload_dy_v_0,
    output wire  [45:0]  io_tri_payload_dy_v_1,
    output wire  [35:0]  io_tri_payload_dy_v_2,
    output wire  [43:0]  io_tri_payload_dy_v_3,
    output wire  [43:0]  io_tri_payload_dy_v_4,
    output wire  [66:0]  io_tri_payload_attr
);

    wire        busy_f, busy_b, push, room, lvalid, take;
    wire [47:0] wdata, rdata;
    wire  [9:0] used;
    assign io_busy = busy_f || busy_b || used != 10'd0;

    hng64_geo_engine #(.FRONT(1'b1), .HEX("rtl/3d/hng64_geo_front.hex"), .PCW(11)) u_front (
        .clk(clk), .reset(reset), .io_start(io_start), .io_entry(io_entry), .io_samsho(io_samsho),
        .io_vlen(io_vlen), .io_dlAddr(io_dlAddr), .io_dlData(io_dlData), .io_wrap_0(io_wrap_0),
        .io_wrap_1(io_wrap_1), .io_wrap_2(io_wrap_2), .io_wrap_3(io_wrap_3), .io_wrap_4(io_wrap_4),
        .io_wrap_5(io_wrap_5), .io_wrap_6(io_wrap_6), .io_wrap_7(io_wrap_7), .io_wrap_8(io_wrap_8),
        .io_wrap_9(io_wrap_9), .io_wrap_10(io_wrap_10), .io_wrap_11(io_wrap_11), .io_wrap_12(io_wrap_12),
        .io_wrap_13(io_wrap_13), .io_wrap_14(io_wrap_14), .io_wrap_15(io_wrap_15), .io_wrap_16(io_wrap_16),
        .io_wrap_17(io_wrap_17), .io_wrap_18(io_wrap_18), .io_wrap_19(io_wrap_19), .io_wrap_20(io_wrap_20),
        .io_wrap_21(io_wrap_21), .io_wrap_22(io_wrap_22), .io_wrap_23(io_wrap_23), .io_wrap_24(io_wrap_24),
        .io_wrap_25(io_wrap_25), .io_wrap_26(io_wrap_26), .io_wrap_27(io_wrap_27), .io_wrap_28(io_wrap_28),
        .io_wrap_29(io_wrap_29), .io_wrap_30(io_wrap_30), .io_wrap_31(io_wrap_31), .io_vBase(io_vBase),
        .io_vRd_valid(io_vRd_valid), .io_vRd_ready(io_vRd_ready), .io_vRd_payload(io_vRd_payload),
        .io_vData_valid(io_vData_valid), .io_vData_payload(io_vData_payload), .io_busy(busy_f),
        .io_tri_ready(1'b0), .io_tri_valid(), .io_tri_payload_v_0_0(), .io_tri_payload_v_0_1(),
        .io_tri_payload_v_1_0(), .io_tri_payload_v_1_1(), .io_tri_payload_v_2_0(), .io_tri_payload_v_2_1(),
        .io_tri_payload_neg(), .io_tri_payload_p0_v_0(), .io_tri_payload_p0_v_1(),
        .io_tri_payload_p0_v_2(), .io_tri_payload_p0_v_3(), .io_tri_payload_p0_v_4(),
        .io_tri_payload_dx_v_0(), .io_tri_payload_dx_v_1(), .io_tri_payload_dx_v_2(),
        .io_tri_payload_dx_v_3(), .io_tri_payload_dx_v_4(), .io_tri_payload_dy_v_0(),
        .io_tri_payload_dy_v_1(), .io_tri_payload_dy_v_2(), .io_tri_payload_dy_v_3(),
        .io_tri_payload_dy_v_4(), .io_tri_payload_attr(), .lk_push(push), .lk_wdata(wdata), .lk_room(room),
        .lk_valid(1'b0), .lk_rdata(48'd0), .lk_take());

    hng64_geo_engine #(.FRONT(1'b0), .HEX("rtl/3d/hng64_geo_back.hex"), .PCW(9)) u_back (
        .clk(clk), .reset(reset), .io_tri_valid(io_tri_valid), .io_tri_ready(io_tri_ready),
        .io_tri_payload_v_0_0(io_tri_payload_v_0_0), .io_tri_payload_v_0_1(io_tri_payload_v_0_1),
        .io_tri_payload_v_1_0(io_tri_payload_v_1_0), .io_tri_payload_v_1_1(io_tri_payload_v_1_1),
        .io_tri_payload_v_2_0(io_tri_payload_v_2_0), .io_tri_payload_v_2_1(io_tri_payload_v_2_1),
        .io_tri_payload_neg(io_tri_payload_neg), .io_tri_payload_p0_v_0(io_tri_payload_p0_v_0),
        .io_tri_payload_p0_v_1(io_tri_payload_p0_v_1), .io_tri_payload_p0_v_2(io_tri_payload_p0_v_2),
        .io_tri_payload_p0_v_3(io_tri_payload_p0_v_3), .io_tri_payload_p0_v_4(io_tri_payload_p0_v_4),
        .io_tri_payload_dx_v_0(io_tri_payload_dx_v_0), .io_tri_payload_dx_v_1(io_tri_payload_dx_v_1),
        .io_tri_payload_dx_v_2(io_tri_payload_dx_v_2), .io_tri_payload_dx_v_3(io_tri_payload_dx_v_3),
        .io_tri_payload_dx_v_4(io_tri_payload_dx_v_4), .io_tri_payload_dy_v_0(io_tri_payload_dy_v_0),
        .io_tri_payload_dy_v_1(io_tri_payload_dy_v_1), .io_tri_payload_dy_v_2(io_tri_payload_dy_v_2),
        .io_tri_payload_dy_v_3(io_tri_payload_dy_v_3), .io_tri_payload_dy_v_4(io_tri_payload_dy_v_4),
        .io_tri_payload_attr(io_tri_payload_attr), .io_busy(busy_b),
        .io_start(io_start && io_entry == 2'd0), .io_entry(2'd0), .io_samsho(1'b0), .io_vlen(24'd0),
        .io_dlAddr(), .io_dlData(16'd0), .io_wrap_0(8'd0), .io_wrap_1(8'd0), .io_wrap_2(8'd0),
        .io_wrap_3(8'd0), .io_wrap_4(8'd0), .io_wrap_5(8'd0), .io_wrap_6(8'd0), .io_wrap_7(8'd0),
        .io_wrap_8(8'd0), .io_wrap_9(8'd0), .io_wrap_10(8'd0), .io_wrap_11(8'd0), .io_wrap_12(8'd0),
        .io_wrap_13(8'd0), .io_wrap_14(8'd0), .io_wrap_15(8'd0), .io_wrap_16(8'd0), .io_wrap_17(8'd0),
        .io_wrap_18(8'd0), .io_wrap_19(8'd0), .io_wrap_20(8'd0), .io_wrap_21(8'd0), .io_wrap_22(8'd0),
        .io_wrap_23(8'd0), .io_wrap_24(8'd0), .io_wrap_25(8'd0), .io_wrap_26(8'd0), .io_wrap_27(8'd0),
        .io_wrap_28(8'd0), .io_wrap_29(8'd0), .io_wrap_30(8'd0), .io_wrap_31(8'd0), .io_vBase(28'd0),
        .io_vRd_valid(), .io_vRd_ready(1'b0), .io_vRd_payload(), .io_vData_valid(1'b0),
        .io_vData_payload(64'd0), .lk_push(), .lk_wdata(), .lk_room(1'b1), .lk_valid(lvalid),
        .lk_rdata(rdata), .lk_take(take));

    hng64_geo_link u_link (.clk(clk), .reset(reset), .push(push), .wdata(wdata), .room(room),
                           .used(used), .valid(lvalid), .rdata(rdata), .take(take));

endmodule

module hng64_geo_engine #(
    parameter bit FRONT = 1'b1,
    parameter     HEX   = "",
    parameter int PCW   = 11                // the microcode ROM's address bits
) (
    input  wire          clk,
    input  wire          reset,             // synchronous
    input  wire          io_start,          // one clock: run from io_entry
    input  wire  [1:0]   io_entry,          // 0 init, 1 clear, 2 upload
    input  wire          io_samsho,         // written into the microcode's registers at init
    input  wire  [23:0]  io_vlen,
    output wire          io_busy,
    output wire  [7:0]   io_dlAddr,         // the display list, data the clock after
    input  wire  [15:0]  io_dlData,
    input  wire  [7:0]   io_wrap_0,  io_wrap_1,  io_wrap_2,  io_wrap_3,
    input  wire  [7:0]   io_wrap_4,  io_wrap_5,  io_wrap_6,  io_wrap_7,
    input  wire  [7:0]   io_wrap_8,  io_wrap_9,  io_wrap_10, io_wrap_11,
    input  wire  [7:0]   io_wrap_12, io_wrap_13, io_wrap_14, io_wrap_15,
    input  wire  [7:0]   io_wrap_16, io_wrap_17, io_wrap_18, io_wrap_19,
    input  wire  [7:0]   io_wrap_20, io_wrap_21, io_wrap_22, io_wrap_23,
    input  wire  [7:0]   io_wrap_24, io_wrap_25, io_wrap_26, io_wrap_27,
    input  wire  [7:0]   io_wrap_28, io_wrap_29, io_wrap_30, io_wrap_31,
    input  wire  [27:0]  io_vBase,          // the vertex ROM's byte offset in DDR3
    output wire          io_vRd_valid,      // hng64_ddram's client port
    input  wire          io_vRd_ready,
    output wire  [27:0]  io_vRd_payload,
    input  wire          io_vData_valid,
    input  wire  [63:0]  io_vData_payload,
    output wire          io_tri_valid,      // the setup record (geo_engine.setup_record)
    input  wire          io_tri_ready,
    output wire  [23:0]  io_tri_payload_v_0_0, io_tri_payload_v_0_1,
    output wire  [23:0]  io_tri_payload_v_1_0, io_tri_payload_v_1_1,
    output wire  [23:0]  io_tri_payload_v_2_0, io_tri_payload_v_2_1,
    output wire          io_tri_payload_neg,
    output wire  [29:0]  io_tri_payload_p0_v_0,
    output wire  [33:0]  io_tri_payload_p0_v_1,
    output wire  [23:0]  io_tri_payload_p0_v_2,
    output wire  [31:0]  io_tri_payload_p0_v_3,
    output wire  [31:0]  io_tri_payload_p0_v_4,
    output wire  [41:0]  io_tri_payload_dx_v_0,
    output wire  [45:0]  io_tri_payload_dx_v_1,
    output wire  [35:0]  io_tri_payload_dx_v_2,
    output wire  [43:0]  io_tri_payload_dx_v_3,
    output wire  [43:0]  io_tri_payload_dx_v_4,
    output wire  [41:0]  io_tri_payload_dy_v_0,
    output wire  [45:0]  io_tri_payload_dy_v_1,
    output wire  [35:0]  io_tri_payload_dy_v_2,
    output wire  [43:0]  io_tri_payload_dy_v_3,
    output wire  [43:0]  io_tri_payload_dy_v_4,
    output wire  [66:0]  io_tri_payload_attr,
    output wire          lk_push,           // the front's side of the link: room for 8 words more
    output wire  [47:0]  lk_wdata,
    input  wire          lk_room,
    input  wire          lk_valid,          // the back's
    input  wire  [47:0]  lk_rdata,
    output wire          lk_take
);

    import hng64_geo_ucode_pkg::*;          // GEO_ENTRY_*, GEO_REG_*: scripts/geo_ucode.py

    localparam int W  = 48;
    localparam int AW = 72;                 // the widest value measured is 58 (sams64 3500)

    // ASHL, SHLI and SHRI shift by one of the amounts their program uses (the package's lists), picked
    // one-hot: each is then a wiring. As shifters by the immediate they were on the clock's worst
    // paths: from the accumulator's sign through ASHL's right shift into the accumulator (-0.45 ns,
    // d1719a3 seed 3), and from M's value through SHLI's into alu2R (-0.20 ns, seed 4).
    localparam int NSH = 16;
    localparam int ASHL_N = FRONT ? GEO_ASHL_N_FRONT : GEO_ASHL_N_BACK;
    localparam int SHLI_N = FRONT ? GEO_SHLI_N_FRONT : GEO_SHLI_N_BACK;
    localparam int SHRI_N = FRONT ? GEO_SHRI_N_FRONT : GEO_SHRI_N_BACK;
    localparam logic [NSH*8-1:0] ASHL_K = FRONT ? GEO_ASHL_FRONT : GEO_ASHL_BACK;
    localparam logic [NSH*8-1:0] SHLI_K = FRONT ? GEO_SHLI_FRONT : GEO_SHLI_BACK;
    localparam logic [NSH*8-1:0] SHRI_K = FRONT ? GEO_SHRI_FRONT : GEO_SHRI_BACK;

    // opcodes: scripts/geo_engine.py OPS, in order
    localparam logic [5:0] NOP = 0, MUL = 1, MAC = 2, MSB = 3, LDA = 4, ADA = 5, ADAV = 6, ASHL = 7,
        ST = 8, STF = 9, STV = 10, DIV = 11, ADD = 12, SUB = 13, MIN = 14, MAX = 15, OR_ = 16,
        AND_ = 17, ADDI = 18, ANDI = 19, SHLI = 20, SHRI = 21, SHLV = 22, MOVI = 23, NEG = 24,
        ABS = 25, SEXT16 = 26, LOG2 = 27, NORM = 28, LDX = 29, STX = 30, TRSQ = 31, TRCP = 32,
        WRAP = 33, DL = 34, VSEEK = 35, VRD = 36, VRDS = 37, AOUT = 38, VOUT = 39, EMIT = 40,
        J = 41, JAL = 42, RET = 43, BZ = 44, BNZ = 45, BLTZ = 46, BGEZ = 47, BLT = 48, BGE = 49,
        BEQ = 50, BNE = 51, BACCN = 52, BACCNN = 53, BGTZ = 54, HALT = 55, STVW = 56, PUT = 57,
        PUTA = 58, GET = 59, GETA = 60, DIVR = 61, STLO = 62;

    function automatic logic [5:0] fOp(input logic [48:0] i); return i[48:43]; endfunction
    function automatic logic [8:0] fD (input logic [48:0] i); return i[42:34]; endfunction
    function automatic logic [8:0] fA (input logic [48:0] i); return i[33:25]; endfunction
    function automatic logic [8:0] fB (input logic [48:0] i); return i[24:16]; endfunction

    wire [31:0][7:0] wrap = {io_wrap_31, io_wrap_30, io_wrap_29, io_wrap_28, io_wrap_27, io_wrap_26,
                             io_wrap_25, io_wrap_24, io_wrap_23, io_wrap_22, io_wrap_21, io_wrap_20,
                             io_wrap_19, io_wrap_18, io_wrap_17, io_wrap_16, io_wrap_15, io_wrap_14,
                             io_wrap_13, io_wrap_12, io_wrap_11, io_wrap_10, io_wrap_9,  io_wrap_8,
                             io_wrap_7,  io_wrap_6,  io_wrap_5,  io_wrap_4,  io_wrap_3,  io_wrap_2,
                             io_wrap_1,  io_wrap_0};

    // ---- the microcode, the tables, the register file -----------------------------------------
    logic [48:0] rom [0:(1 << PCW) - 1];
    logic [16:0] rsqRom [0:255];
    logic [11:0] rcpRom [0:1023];
    initial begin
        $readmemh(HEX, rom);
        $readmemh("rtl/3d/hng64_geo_rsq.hex", rsqRom);
        $readmemh("rtl/3d/hng64_geo_rcp.hex", rcpRom);
    end
    (* ramstyle = "M10K" *) logic signed [W-1:0] rfA [0:511];
    (* ramstyle = "M10K" *) logic signed [W-1:0] rfB [0:511];
    (* ramstyle = "M10K" *) logic signed [W-1:0] rfX [0:511];    // indexed reads and EMIT's

    // ---- state ----------------------------------------------------------------------------------
    logic        running, validD, validE, mValid, mWrites, mAccOp, wValid;
    // brPending stays where it is written. Quartus moved it back through the branch's `taken`, which left
    // three LUTs of that test ahead of eLive and of everything eLive gates: from there into GETA's
    // attribute write missed clk3d by 0.205 ns (b309683 seed 3), into AOUT's by 0.033 and into alu2R's
    // enable by 0.062 (76189a4 seed 4).
    (* dont_retime *) logic brPending;
    logic  [1:0] cfgStep, mulOp, accOp;     // mulOp: 0 none, 1 MUL, 2 MAC, 3 MSB; accOp: 0, set, add, shift
    logic [10:0] pcSeq, brTarget, pcD, pcE;
    logic [48:0] instrD, instrE, mInstr;
    logic signed [W-1:0]  mVal, wVal, rdA, rdB, rdXraw, rdXq, stxD;
    logic  [8:0] wReg;
    logic signed [AW-1:0] acc, prod, accVal;
    logic [NSH-1:0]       mShK;             // ASHL's amount, one-hot over ASHL_K
    logic [NSH-1:0]       mShKnow;
    always_comb for (int k = 0; k < NSH; k++) mShKnow[k] = k < ASHL_N && imm[7:0] == ASHL_K[8 * k +: 8];
    logic [NSH-1:0]       eShlK, eShrK;     // E's immediate, one-hot over SHLI_K and SHRI_K

    logic stall;                            // E holds: F, D and E keep their instructions
    logic suV1, suV2, mSu, suHaz;           // the store unit (below)
    logic [8:0] suD1, suD2, mSuD;
    logic emBusy, triValid;                 // EMIT's copy running, its record not yet taken
    logic waiting;                          // the back's, at a polygon's first word (GET with i = 1)
    assign io_busy = (running && !waiting) || cfgStep != 2'd0 || suV1 || suV2 || mSu || emBusy || triValid;

    wire [10:0] fetch = brPending ? brTarget : pcSeq;
    always_ff @(posedge clk) if (!stall) instrD <= rom[fetch[PCW-1:0]];

    // ---- E --------------------------------------------------------------------------------------
    wire        eLive = validE && !brPending;      // the instruction after a taken branch is dropped
    wire  [5:0] o  = fOp(instrE);
    wire  [8:0] d  = fD(instrE);
    wire  [8:0] ra = fA(instrE);
    wire  [8:0] rb = fB(instrE);
    wire signed [15:0] imm = instrE[15:0];
    wire signed [W-1:0] immW = W'(imm);

    // Forwarding: M's result, else W's, else the register file; r0 reads 0. Which one is decided a
    // clock early, into registers (below, from what E, M and W will hold), so E's path is a mux.
    logic selMA, selMB, selWA, selWB, zeroA, zeroB;
    wire signed [W-1:0] a = zeroA ? '0 : (selMA ? mVal : (selWA ? wVal : rdA));
    wire signed [W-1:0] b = zeroB ? '0 : (selMB ? mVal : (selWB ? wVal : rdB));
    // A register branch's operands without M's value: mVal reaches everything, and through the
    // compares into brPending it missed clk3d (2373ebe seed 1, -0.099 ns). A branch whose operand
    // is M's result waits a clock (brFwd) and takes it from W. So does a multiply: from M's value,
    // which retiming leaves part of the ALU behind, through the select into the multiplier's first
    // stage was the path that missed in four seeds of six (84e5f17 seed 3 +0.060 ns, 746f29b seed 4
    // -0.068, 37 endpoints each).
    logic brFwd;
    wire signed [W-1:0] aBr = zeroA ? '0 : (selWA ? wVal : rdA);
    wire signed [W-1:0] bBr = zeroB ? '0 : (selWB ? wVal : rdB);
    // The multiplier's operands, with copies of W's value of their own, kept apart so each can sit by the
    // multiplier's blocks: from wVal, placed by the register file 23 columns from them, through aBr
    // into the multiplier's first stage missed clk3d by 0.255 ns, 5.7 of its 9.9 ns in two routes
    // (05f03b5 seed 3, the back engine, 37 endpoints).
    (* preserve, dont_merge *) logic signed [35:0] wValMA, wValMB;
    wire signed [35:0] aMul = zeroA ? '0 : (selWA ? wValMA : rdA[35:0]);
    wire signed [35:0] bMul = zeroB ? '0 : (selWB ? wValMB : rdB[35:0]);

    // E's op classes, decoded from D's instruction and loaded with it, so what picks a result is
    // registers and not E's opcode.
    //   eAlu: ADD SUB OR AND ADDI ANDI MOVI
    //   eMc:  LDX TRSQ TRCP DL (VRD GET) VRDS, slowR's ops (SHLV LOG2 NORM), the alu2 ones, DIVR
    //   eAlu2: MIN MAX SHLI SHRI NEG ABS SEXT16 WRAP
    //   eIsMc: every op that holds E (header); eAccBr: BACCN BACCNN DIV, which wait on M's accumulator
    //   eWait: VRD VRDS GET GETA DIVR, done when their word is there
    //   eSt: the stores; eWrM: an op that writes a register through M (eAlu or eMc)
    function automatic logic regBr(input logic [5:0] op);
        regBr = op == BZ || op == BNZ || op == BLTZ || op == BGEZ || op == BGTZ || twoBr(op);
    endfunction
    function automatic logic twoBr(input logic [5:0] op);
        twoBr = op == BLT || op == BGE || op == BEQ || op == BNE;
    endfunction
    function automatic logic oneBr(input logic [5:0] op);
        oneBr = op == BZ || op == BNZ || op == BLTZ || op == BGEZ || op == BGTZ;
    endfunction
    function automatic logic isMul(input logic [5:0] op);
        isMul = op == MUL || op == MAC || op == MSB;
    endfunction
    // the ops that take no operand from M (brFwd), and those of them that read b
    function automatic logic noFwd(input logic [5:0] op);
        noFwd = regBr(op) || isMul(op);
    endfunction
    function automatic logic noFwdB(input logic [5:0] op);
        noFwdB = twoBr(op) || isMul(op);
    endfunction
    // STV and STVW take b, their shift, the same way: from M's value through the forward, the add of the
    // immediate and the test for a left shift into the store's shift amount it missed clk3d by 0.37 ns
    // (384f5b8 seed 5)
    function automatic logic noFwdBOnly(input logic [5:0] op);
        noFwdBOnly = op == STV || op == STVW;
    endfunction
    // op waits for the register dst: it is its a, or its b, and op takes that one unforwarded
    function automatic logic waitsFor(input logic [5:0] op, input logic [8:0] dst, input logic [8:0] ra_, input logic [8:0] rb_);
        waitsFor = (noFwd(op) && (dst == ra_ || (noFwdB(op) && dst == rb_))) || (noFwdBOnly(op) && dst == rb_);
    endfunction
    function automatic logic isSt(input logic [5:0] op);
        isSt = op == ST || op == STF || op == STV || op == STVW || op == STLO;
    endfunction
    function automatic logic isMcOp(input logic [5:0] op);
        case (op)
            LDX, STX, TRSQ, TRCP, DL, VRD, VRDS, GET, GETA, DIVR, SHLV, LOG2, NORM,
            MIN, MAX, SHLI, SHRI, NEG, ABS, SEXT16, WRAP, LDA, ADA, ADAV: isMcOp = 1'b1;
            default:                                                       isMcOp = 1'b0;
        endcase
    endfunction
    wire  [5:0] dOp = fOp(instrD);
    logic [6:0] eAlu;
    // [9] MIN and MAX, [7] the other alu2 ops: told apart from eAlu2 in the pick of M's next value it
    // missed clk3d by 0.452 ns (b4c5291 seed 5, the front engine)
    logic [9:0] eMc;
    logic [7:0] eAlu2;
    // Branches: [0] always (J JAL RET HALT), [1] BACCN, [2] BACCNN, and by the compare of a with b (0 for the
    // one-operand ones, zeroB): [3] a < b, [4] a >= b, [5] a == b, [6] a != b, [7] a > b.
    logic [7:0] eBr;
    logic       eLog2, eIsMc, eAccBr, eLdx, eStx, eEmit, eSt, eWrM, eWait, ePut;
    always_ff @(posedge clk)
        if (reset) begin
            eAlu <= '0; eMc <= '0; eAlu2 <= '0; eLdx <= 1'b0; eLog2 <= 1'b0;
            eIsMc <= 1'b0; eAccBr <= 1'b0; eStx <= 1'b0; eEmit <= 1'b0; eSt <= 1'b0; eWrM <= 1'b0;
            eWait <= 1'b0; ePut <= 1'b0; eBr <= '0;
        end else if (!stall) begin
            eBr    <= {dOp == BGTZ, dOp == BNZ || dOp == BNE, dOp == BZ || dOp == BEQ, dOp == BGEZ || dOp == BGE,
                       dOp == BLTZ || dOp == BLT, dOp == BACCNN, dOp == BACCN,
                       dOp == J || dOp == JAL || dOp == RET || dOp == HALT};
            eLdx   <= dOp == LDX;
            eWait  <= dOp == VRD || dOp == VRDS || dOp == GET || dOp == GETA || dOp == DIVR;
            ePut   <= FRONT && (dOp == PUT || dOp == PUTA);
            eLog2  <= dOp == LOG2;
            eIsMc  <= isMcOp(dOp);
            eAccBr <= dOp == BACCN || dOp == BACCNN || dOp == DIV;
            eStx   <= dOp == STX;
            eEmit  <= !FRONT && dOp == EMIT;
            eSt    <= isSt(dOp);
            eWrM   <= dOp == MOVI || dOp == ANDI || dOp == ADDI || dOp == AND_ || dOp == OR_ || dOp == SUB ||
                      dOp == ADD || (isMcOp(dOp) && !(dOp == STX || dOp == GETA || dOp == LDA || dOp == ADA ||
                      dOp == ADAV));
            eAlu  <= {dOp == MOVI, dOp == ANDI, dOp == ADDI, dOp == AND_, dOp == OR_, dOp == SUB, dOp == ADD};
            eMc   <= {dOp == MIN || dOp == MAX,
                      dOp == DIVR,
                      dOp == SHLI || dOp == SHRI || dOp == NEG || dOp == ABS ||
                          dOp == SEXT16 || dOp == WRAP,
                      dOp == SHLV || dOp == LOG2 || dOp == NORM,
                      FRONT && dOp == VRDS, dOp == VRD || dOp == GET, FRONT && dOp == DL,
                      !FRONT && dOp == TRCP, FRONT && dOp == TRSQ, dOp == LDX};
            eAlu2 <= {FRONT && dOp == WRAP, dOp == SEXT16, dOp == ABS, dOp == NEG, dOp == SHRI, dOp == SHLI,
                      dOp == MAX, dOp == MIN};
            for (int k = 0; k < NSH; k++) begin
                eShlK[k] <= k < SHLI_N && instrD[5:0] == SHLI_K[8 * k +: 6];
                eShrK[k] <= k < SHRI_N && instrD[5:0] == SHRI_K[8 * k +: 6];
            end
        end

    // ALU
    function automatic logic [5:0] topBit(input logic [W-1:0] v);    // the highest set bit's index
        topBit = '0;
        for (int i = 0; i < W; i++) if (v[i]) topBit = 6'(i);
    endfunction
    function automatic logic signed [W-1:0] shiftBy(input logic signed [W-1:0] v, input logic signed [7:0] sh);
        logic signed [7:0] nsh;                                      // sh > 0 left, < 0 arithmetic right
        nsh = -sh;
        shiftBy = (sh >= 0) ? (v <<< sh[5:0]) : (v >>> nsh[5:0]);
    endfunction
    logic signed [W-1:0] alu;
    always_comb begin
        alu = '0;
        if (eAlu[0]) alu |= a + b;
        if (eAlu[1]) alu |= a - b;
        if (eAlu[2]) alu |= a | b;
        if (eAlu[3]) alu |= a & b;
        if (eAlu[4]) alu |= a + immW;
        if (eAlu[5]) alu |= a & immW;
        if (eAlu[6]) alu |= immW;
    end
    wire aluWrites = |eAlu;
    wire mcWrites  = |eMc;
    wire accBranchHazard = mValid && mAccOp && eAccBr;

    // ---- multi-cycle operations -------------------------------------------------------------------
    logic  [1:0] mcStep;
    logic        mcDone, mcFinal, stxWrite, vWordReady;
    logic  [8:0] xAddr, stxAddr;
    always_ff @(posedge clk) rdXraw <= rfX[xAddr];
    // the bypass from the write just made: decided a clock early from this clock's write and read
    // addresses (W's register next clock and xAddr's)
    logic bypX;
    wire signed [W-1:0] rdX = bypX ? wVal : rdXraw;
    always_ff @(posedge clk) rdXq <= rdX;                            // EMIT's copy, a clock later
    logic [16:0] rsqV;
    logic [11:0] rcpV;
    always_ff @(posedge clk) begin
        rsqV <= rsqRom[a[7:0]];
        rcpV <= rcpRom[a[9:0]];
    end
    assign io_dlAddr = a[7:0];

    logic        vWordValid;                // E's awaited word: the vertex ROM's, or the link's
    logic [W-1:0] vWord;
    logic        divReady;
    wire         waitOk = (o == DIVR) ? divReady : vWordValid;

    logic [AW-1:0]  divRem;
    logic [47:0]    divDen, divQ;
    logic           divNeg;
    logic  [5:0]    divLeft;
    logic  [1:0]    divSt;                  // 0 none, 1 the shift, 2 the bits, 3 the sign
    logic signed [W-1:0] divR;
    logic [109:0]   divD;                   // den << (divLeft - 1): 48 bits shifted up to 62

    // the triangle out, and the attributes AOUT sets, at their own widths
    logic        aFlat, aBlend, aTex4bpp;
    logic  [3:0] aTexIndex;
    logic  [1:0] aSub;
    logic  [6:0] aHoff, aVoff;
    logic [15:0] aPal;
    logic  [8:0] aScrollX, aScrollY;
    logic  [4:0] aWrapX, aWrapY;
    wire  [66:0] attrBits = {aWrapY, aWrapX, aScrollY, aScrollX, aPal, aVoff, aHoff, aSub, aTexIndex,
                             aTex4bpp, aBlend, aFlat};
    logic [23:0] tV00, tV01, tV10, tV11, tV20, tV21;
    logic        tNeg;
    logic [29:0] tP0_0;  logic [33:0] tP0_1;  logic [23:0] tP0_2;  logic [31:0] tP0_3;  logic [31:0] tP0_4;
    logic [41:0] tDx_0;  logic [45:0] tDx_1;  logic [35:0] tDx_2;  logic [43:0] tDx_3;  logic [43:0] tDx_4;
    logic [41:0] tDy_0;  logic [45:0] tDy_1;  logic [35:0] tDy_2;  logic [43:0] tDy_3;  logic [43:0] tDy_4;
    logic [66:0] tAttr;
    logic  [4:0] emitCount;
    logic  [8:0] emitBase;

    // SHLV, LOG2 and NORM take their operands a clock before they compute and find the top bit and
    // the shift a clock before they shift. The alu2 ops compute at step 0 (alu2R), MIN and MAX at step 1
    // from their operands latched at step 0. LDA, ADA and
    // ADAV latch their operand and shift a step before the shift into accVal.
    logic signed [W-1:0]  slowA, slowR, alu2B;
    logic  [6:0]          accSh;
    logic signed [7:0]    slowB, slowSh;
    logic [48:0]          stT;
    // not retimed: moved ahead of stSh1's negate and decrement, the shift missed clk3d by 0.30 ns (75cfd98 seed 3)
    (* dont_retime *) logic [6:0] stAmt;
    logic                 stLeft, stRnd;
    logic  [5:0]          slowTop;
    logic                 slowPos;          // slowA > 0

    // suHaz: E's op names a store's register, or reads copy X, while the store is in the unit
    // (decided a clock early, below); portHaz: a store's result takes M next clock, so an op that
    // would write through M then waits
    wire portHaz = suV2 && eWrM && (!eIsMc || mcFinal || eWait);
    // what an op waits for outside the pipeline: EMIT's copy, the link's room
    // (the room through a register of the engine's own: from the link's, placed by its memory, into E's
    // hold missed clk3d by 0.343 ns, b4c5291 seed 5, 12 endpoints)
    (* preserve, dont_merge *) logic roomQ;
    always_ff @(posedge clk) roomQ <= !reset && lk_room;
    wire useHaz = (emBusy && (eLdx || eStx)) || (eEmit && (emBusy || triValid)) || (ePut && !roomQ);
    wire mcGo = eLive && eIsMc && !accBranchHazard && !suHaz && !portHaz && !useHaz;

    // An op's last step is known the clock before (eWait's aside), so its
    // completion is a register: mcFinal, from E's op and its next step.
    function automatic logic finalAt(input logic [5:0] op, input logic [1:0] step);
        case (op)
            LDX, TRSQ, TRCP, DL, LDA, ADA, ADAV,
            SHLI, SHRI, NEG, ABS, SEXT16, WRAP:             finalAt = step != 0;
            STX, MIN, MAX:                                  finalAt = step == 2;
            SHLV, LOG2, NORM:                               finalAt = step == 3;
            default:                                        finalAt = 1'b0;
        endcase
    endfunction
    assign mcDone     = mcGo && (mcFinal || (eWait && waitOk));
    assign vWordReady = mcGo && eWait && !eMc[8] && vWordValid;

    // the indexed read's address: EMIT's record while it is copied, STX's source at step 0, else a + b. The
    // read is used only by a live op, so it need not wait for mcGo.
    always_comb begin
        xAddr = 9'(a + b);
        if (eStx && mcStep == 2'd0) xAddr = d;
        if (emBusy) xAddr = emitBase + 9'(emitCount);
    end

    // the steps' registers
    wire [47:0]   bAbs   = b[W-1] ? 48'(-b) : 48'(b);
    // A divide step's subtract, in two halves, the high one for both borrows of the low: its borrow
    // out is the compare. As one compare of AW bits and then the subtract's enable it missed clk3d
    // by 0.49 ns (70d2869 seed 3).
    localparam int DH = AW / 2;
    wire [DH:0]      divLo  = {1'b0, divRem[DH-1:0]} - {1'b0, divD[DH-1:0]};
    wire [AW-DH:0]   divHi0 = {1'b0, divRem[AW-1:DH]} - {1'b0, divD[AW-1:DH]};
    wire [AW-DH:0]   divHi1 = {1'b0, divRem[AW-1:DH]} - {1'b0, divD[AW-1:DH]} - 1'b1;
    wire [AW-DH:0]   divHi  = divLo[DH] ? divHi1 : divHi0;
    wire          divTake = divD[109:AW] == 0 && !divHi[AW-DH];
    always_ff @(posedge clk)
        if (mcGo)
            case (o)
                STX:
                    if (mcStep == 1) begin
                        stxD    <= (d == 0) ? '0 : rdX;
                        stxAddr <= 9'(a + b);
                    end
                SHLV, LOG2, NORM:
                    if (mcStep == 0) begin
                        slowA <= a;
                        slowB <= (o == SHLV) ? b[7:0] : imm[7:0];
                    end else if (mcStep == 1) begin
                        slowTop <= topBit(slowA);
                        slowPos <= slowA > 0;
                        slowSh  <= (o == SHLV) ? slowB : slowB - $signed({2'b00, topBit(slowA)});
                    end
                MIN, MAX:
                    if (mcStep == 0) begin
                        slowA <= a;
                        alu2B <= b;
                    end
                LDA, ADA, ADAV:
                    if (mcStep == 0) begin
                        slowA <= a;
                        accSh <= (o == ADAV) ? b[6:0] : imm[6:0];
                    end
                default: ;
            endcase

    // The divide, beside the pipeline: restoring, on magnitudes; the quotient under 2^imm. den << k is
    // held and shifted down a bit a step, so a step is one compare and one subtract.
    wire divGo = eLive && !stall && o == DIV;
    // The operands are taken on every clock a live DIV is in E, the last of them the clock it goes: only
    // the states wait for the stall. (A live op in E always goes, and a divide still running when the next
    // DIV reaches E has had its DIVR or is given up.) Taken on divGo, from brFwd through the stall into
    // divRem it missed clk3d by 0.514 ns (d363cc6 seed 5).
    wire divLoad = eLive && o == DIV;
    always_ff @(posedge clk) begin
        case (divSt)
            2'd1: begin
                divD <= 110'(divDen) << 6'(divLeft - 6'd1);
                // the accumulator's magnitude, a clock after the accumulator is taken: taken as the
                // magnitude, from the accumulator through the negate it missed clk3d by 0.04 ns
                // (919ece3 seed 5)
                if (divRem[AW-1]) divRem <= -divRem;
            end
            2'd2: if (divLeft != 0) begin
                if (divTake) divRem <= {divHi[AW-DH-1:0], divLo[DH-1:0]};
                divQ    <= {divQ[46:0], divTake};
                divD    <= divD >> 1;
                divLeft <= divLeft - 6'd1;
            end
            2'd3: divR <= divNeg ? -$signed(W'(divQ)) : $signed(W'(divQ));
            default: ;
        endcase
        if (divLoad) begin
            divRem  <= AW'(acc);
            divDen  <= bAbs;
            divNeg  <= (acc < 0) != (b < 0);
            divQ    <= '0;
            divLeft <= imm[5:0];
        end
        if (reset) begin
            divSt    <= 2'd0;
            divReady <= 1'b0;
        end else if (divGo) begin
            divSt    <= 2'd1;
            divReady <= 1'b0;
        end else begin
            if (divSt == 2'd1 || (divSt == 2'd2 && divLeft == 0) || divSt == 2'd3) divSt <= divSt + 2'd1;
            if (divSt == 2'd3) divReady <= 1'b1;
        end
    end

    // EMIT: the setup record, R[a .. a + 21], out through copy X and rdXq (address at count c, data at
    // c + 2), then offered. The attributes are taken with it.
    wire emGo = eLive && !stall && eEmit;
    always_ff @(posedge clk) begin
        if (emGo) begin
            emitBase  <= ra;
            emitCount <= '0;
            tAttr     <= attrBits;
        end else if (emBusy) begin
            emitCount <= emitCount + 5'd1;
        end
        if (emBusy)
            case (emitCount)
                5'd2:  tV00  <= rdXq[23:0];
                5'd3:  tV01  <= rdXq[23:0];
                5'd4:  tV10  <= rdXq[23:0];
                5'd5:  tV11  <= rdXq[23:0];
                5'd6:  tV20  <= rdXq[23:0];
                5'd7:  tV21  <= rdXq[23:0];
                5'd8:  tNeg  <= rdXq[0];
                5'd9:  tP0_0 <= rdXq[29:0];
                5'd10: tP0_1 <= rdXq[33:0];
                5'd11: tP0_2 <= rdXq[23:0];
                5'd12: tP0_3 <= rdXq[31:0];
                5'd13: tP0_4 <= rdXq[31:0];
                5'd14: tDx_0 <= rdXq[41:0];
                5'd15: tDx_1 <= rdXq[45:0];
                5'd16: tDx_2 <= rdXq[35:0];
                5'd17: tDx_3 <= rdXq[43:0];
                5'd18: tDx_4 <= rdXq[43:0];
                5'd19: tDy_0 <= rdXq[41:0];
                5'd20: tDy_1 <= rdXq[45:0];
                5'd21: tDy_2 <= rdXq[35:0];
                5'd22: tDy_3 <= rdXq[43:0];
                5'd23: tDy_4 <= rdXq[43:0];
                default: ;
            endcase
    end

    // the step counter, EMIT's and the triangle's valid
    logic [1:0] mcStepNext;
    always_comb begin
        mcStepNext = mcStep;
        if (mcGo)
            case (o)
                LDX, TRSQ, TRCP, DL, LDA, ADA, ADAV:
                                        if (mcStep == 0) mcStepNext = 2'd1;
                STX, MIN, MAX, SHLI, SHRI, NEG, ABS, SEXT16, WRAP:
                                        if (mcStep == 0) mcStepNext = 2'd1;
                                        else if (mcStep == 1) mcStepNext = 2'd2;
                SHLV, LOG2, NORM:       if (mcStep != 3) mcStepNext = mcStep + 2'd1;
                default: ;
            endcase
        if (mcDone) mcStepNext = 2'd0;
    end
    wire triFire = triValid && io_tri_ready;
    always_ff @(posedge clk)
        if (reset) begin
            mcStep   <= '0;
            mcFinal  <= 1'b0;
            stxWrite <= 1'b0;
            triValid <= 1'b0;
            emBusy   <= 1'b0;
        end else begin
            mcStep   <= mcStepNext;
            // E holds its op next clock only on a stall
            mcFinal  <= stall && finalAt(o, mcStepNext);
            stxWrite <= mcGo && eStx && mcStep == 2'd1;
            if (triFire) triValid <= 1'b0;
            if (emGo) emBusy <= 1'b1;
            if (emBusy && emitCount == 5'd23) begin
                emBusy   <= 1'b0;
                triValid <= 1'b1;
            end
        end

    // ---- E's hold, branches, and the hand-over to M ------------------------------------------------
    assign stall = eLive && (accBranchHazard || brFwd || suHaz || portHaz || useHaz || (eIsMc && !mcDone)) ||
                   cfgStep != 2'd0;
    wire eGo = eLive && !stall;
    // The go of an op that is not multi-cycle: for it eIsMc is false and stall is the hazards alone
    // (portHaz is never an op's that does not write through M). The branches, AOUT and VSEEK go on it.
    wire goNotMc = eLive && !accBranchHazard && !brFwd && !suHaz && !useHaz && cfgStep == 2'd0;

    // One compare for all of them and the kind from registers: with a test for each op and the opcode's
    // pick behind them, from the register file into brPending missed clk3d by 0.811 and 0.259 ns
    // (b4c5291 seed 5, the front and the back engine; c8d05a1 seed 4 by 0.001).
    logic [10:0] target;
    logic [10:0] retStack [0:3];
    logic  [1:0] retSp;
    wire         cmpLt = aBr < bBr;
    wire         cmpEq = aBr == bBr;
    wire         cmpT  = (eBr[3] && cmpLt) || (eBr[4] && !cmpLt) || (eBr[5] && cmpEq) || (eBr[6] && !cmpEq) ||
                         (eBr[7] && !cmpLt && !cmpEq);
    wire         taken = cmpT || eBr[0] || (eBr[1] && acc < 0) || (eBr[2] && acc >= 0);
    always_comb                             // read with eGo only
        case (o)
            RET:     target = retStack[2'(retSp - 2'd1)];
            HALT:    target = pcE;
            default: target = imm[10:0];
        endcase
    always_ff @(posedge clk) begin
        if (goNotMc && o == JAL) retStack[retSp] <= pcE + 11'd1;
        if (FRONT && goNotMc && o == AOUT)
            case (d[3:0])
                4'd0:  aFlat     <= a[0];
                4'd1:  aBlend    <= a[0];
                4'd2:  aTex4bpp  <= a[0];
                4'd3:  aTexIndex <= a[3:0];
                4'd4:  aSub      <= a[1:0];
                4'd5:  aHoff     <= a[6:0];
                4'd6:  aVoff     <= a[6:0];
                4'd7:  aPal      <= a[15:0];
                4'd8:  aScrollX  <= a[8:0];
                4'd9:  aScrollY  <= a[8:0];
                4'd10: aWrapX    <= a[4:0];
                4'd11: aWrapY    <= a[4:0];
                default: ;
            endcase
        if (vWordReady && o == GETA)                    // attrBits, the front's, in two words
            if (!imm[0]) {aPal[7:0], aVoff, aHoff, aSub, aTexIndex, aTex4bpp, aBlend, aFlat} <= vWord[30:0];
            else         {aWrapY, aWrapX, aScrollY, aScrollX, aPal[15:8]} <= vWord[35:0];
        // brTarget is read only while brPending is set, so it loads on every eGo and the branch
        // compares reach brPending alone
        if (eGo) brTarget <= target;
    end

    // slowR, SHLV, LOG2 and NORM's result, every clock by E's class: each reads it
    // the clock after the step that makes it, so the step need not pick the load. LOG2's test for a
    // positive operand is slowPos, made with slowTop: made here it missed clk3d by 0.603 ns (3c3a24a seed 3).
    always_ff @(posedge clk)
        slowR <= eLog2 ? (slowPos ? $signed(W'(slowTop)) : $signed({W{1'b1}})) :
                         shiftBy(slowA, slowSh);

    // the alu2 ops' result, from E's operands at step 0 into alu2R, which M takes at step 1: from
    // operands latched at step 0 through the op into M it missed clk3d by 1.23 ns (1a04114 seed 1).
    // MIN and MAX compare b too, and from the register file's copy B through the compare it missed by
    // 1.30 ns (3f41ccc seed 6649): they compare latched operands at step 1 into mmA, and M takes the
    // pick at step 2 (through the compare into the pick it missed by 0.024 ns, 1c73799 seed 6649).
    logic signed [W-1:0] alu2Next, alu2R;
    logic                mmA;               // MIN or MAX picks slowA
    always_ff @(posedge clk)
        if (mcGo && mcStep == 2'd1) mmA <= eAlu2[0] ? slowA < alu2B : slowA > alu2B;
    always_comb begin
        alu2Next = '0;
        for (int k = 0; k < SHLI_N; k++) if (eAlu2[2] && eShlK[k]) alu2Next |= a <<< SHLI_K[8 * k +: 6];
        for (int k = 0; k < SHRI_N; k++) if (eAlu2[3] && eShrK[k]) alu2Next |= a >>> SHRI_K[8 * k +: 6];
        if (eAlu2[4]) alu2Next |= -a;
        if (eAlu2[5]) alu2Next |= (a < 0) ? -a : a;
        if (eAlu2[6]) alu2Next |= W'($signed(a[15:0]));
        if (eAlu2[7]) alu2Next |= $signed(W'(wrap[a[4:0]]));
    end
    // alu2R loads on every clock of step 0, not only the one the op goes: the step moves on only with
    // mcGo, so what M takes is that clock's. With mcGo in its enable, from the branch's `taken` (which
    // Quartus leaves behind brPending's registers) through eLive and mcGo into alu2R missed clk3d by
    // 0.062 ns (76189a4 seed 4, the front engine).
    always_ff @(posedge clk) if (mcStep == 2'd0) alu2R <= alu2Next;

    // ---- the store unit ---------------------------------------------------------------------------
    // A store's shift s is STV's and STVW's b + i, else i. Rounded half up, acc / 2^s is
    // (acc >>> (s - 1)) with its bit 0 added to the bits above, so U1 shifts by s - 1 (left by -s for
    // s <= 0, bit 0 then clear) and U2 adds. U1's registers load from E every clock and count only
    // with suV1, so stall is not their enable. A store issued at c reads the accumulator at c + 1:
    // the op before it has left M by then and the op after it has not.
    logic signed [7:0] stSh1;
    always_comb stSh1 = (o == STV || o == STVW) ? bBr[7:0] + imm[7:0] : imm[7:0];
    wire signed [AW-1:0] stRight = acc >>> stAmt;
    logic stRnd2, stLow;                    // stLow: STLO, the low 35 bits
    always_ff @(posedge clk) begin
        stLeft <= stSh1 <= 0;
        stAmt  <= (stSh1 <= 0) ? 7'(-stSh1) : 7'(stSh1 - 8'sd1);
        stRnd  <= o != STF && o != STLO;
        stLow  <= o == STLO;
        suD1   <= d;
        stT    <= stLow ? {13'd0, acc[34:0], 1'b0} : stLeft ? {acc[47:0] << stAmt, 1'b0} : stRight[48:0];
        stRnd2 <= stRnd;
        suD2   <= suD1;
        mSuD   <= suD2;
    end
    always_ff @(posedge clk)
        if (reset) begin
            suV1 <= 1'b0;
            suV2 <= 1'b0;
            mSu  <= 1'b0;
        end else begin
            suV1 <= eGo && eSt && d != 0;
            suV2 <= suV1;
            mSu  <= suV2;
        end
    wire [W-1:0] stOut = stT[48:1] + W'(stRnd2 & stT[0]);

    // the multi-cycle result, by class: taken only on the clock the op completes
    logic signed [W-1:0] mcVal;
    always_comb begin
        mcVal = '0;
        if (eMc[0]) mcVal |= rdX;
        if (eMc[1]) mcVal |= W'(rsqV);
        if (eMc[2]) mcVal |= W'(rcpV);
        if (eMc[3]) mcVal |= W'(io_dlData);
        if (eMc[4]) mcVal |= vWord;
        if (eMc[5]) mcVal |= W'($signed(vWord[15:0]));
        if (eMc[6]) mcVal |= slowR;
        if (eMc[7]) mcVal |= alu2R;
        if (eMc[8]) mcVal |= divR;
        if (eMc[9]) mcVal |= mmA ? slowA : alu2B;
    end
    always_ff @(posedge clk) begin
        mVal <= suV2 ? $signed(stOut) : mcVal | alu;
        if (eGo) begin
            prod   <= aMul * bMul;
            accVal <= AW'(slowA) <<< accSh;
            // only ASHL uses this
            mShK <= mShKnow;
        end
    end

`ifndef SYNTHESIS
    // simulation only: a shift whose amount is not in its program's list would give 0
    always_ff @(posedge clk)
        if (!reset && eLive && ((o == ASHL && eGo && !(|(mShKnow))) || (o == SHLI && !(|eShlK)) || (o == SHRI && !(|eShrK)))) begin
            $display("FAILURE hng64_geo: a shift by %0d is not in the microcode's list", $signed(imm[7:0]));
            $finish;
        end
`endif

    // ---- M ---------------------------------------------------------------------------------------
    wire  [8:0] mDst = fD(mInstr);
    logic signed [AW-1:0] accNext;
    always_comb begin
        accNext = acc;
        case (mulOp)
            2'd1: accNext = prod;
            2'd2: accNext = acc + prod;
            2'd3: accNext = acc - prod;
            default: ;
        endcase
        case (accOp)
            2'd1: accNext = accVal;
            2'd2: accNext = acc + accVal;
            2'd3: begin
                accNext = '0;
                for (int k = 0; k < ASHL_N; k++)
                    if (mShK[k])
                        accNext |= ASHL_K[8 * k + 7] ? (acc >>> 7'(-ASHL_K[8 * k +: 7])) : (acc <<< ASHL_K[8 * k +: 7]);
            end
            default: ;
        endcase
    end

    // the one write port: the configuration at init, STX, or M (E's op or a store's result)
    // wrEnP and wrAddrP: the same without the configuration, for the tests of what E forwards. No op
    // is in E in its two clocks nor the one after (validD and validE are clear), so the tests need
    // not know it: from cfgStep through the address into selWA missed clk3d by 0.618 ns (b4c5291
    // seed 5, the front engine).
    logic        wrEn, wrEnP;
    logic  [8:0] wrAddr, wrAddrP;
    logic signed [W-1:0] wrData;
    always_comb begin
        wrEn   = (mValid && mWrites && mDst != 0) || mSu;
        wrAddr = mSu ? mSuD : mDst;
        wrData = mVal;
        if (stxWrite) begin
            wrEn   = 1'b1;
            wrAddr = stxAddr;
            wrData = stxD;
        end
        wrEnP   = wrEn;
        wrAddrP = wrAddr;
        if (cfgStep == 2'd1) begin
            wrEn   = 1'b1;
            wrAddr = 9'(GEO_REG_SAMSHO);
            wrData = W'(io_samsho);
        end
        if (cfgStep == 2'd2) begin
            wrEn   = 1'b1;
            wrAddr = 9'(GEO_REG_VLEN);
            wrData = W'(io_vlen);
        end
    end
    // Whether that write is to the indexed read's address, for bypX, without a + b's carry chain:
    // a + b == k where every bit of a ^ b ^ k is the carry into it, and the carry out of a bit that
    // matches is a&b | (a|b)&~k. Quartus had moved bypX's register back through the compare of the
    // sum, and from it through that compare and rdX into mVal missed clk3d by 0.078 ns (bb72d86 seed 4,
    // the front engine).
    wire  [8:0] xSumZ = a[8:0] ^ b[8:0] ^ wrAddrP;
    wire  [8:0] xSumC = {(a[7:0] & b[7:0]) | ((a[7:0] | b[7:0]) & ~wrAddrP[7:0]), 1'b0};
    wire        xHit  = emBusy ? wrAddrP == xAddr : (eStx && mcStep == 2'd0) ? wrAddrP == d : xSumZ == xSumC;
`ifdef VERILATOR
    always_ff @(posedge clk) if (!reset && xHit != (wrAddrP == xAddr)) begin
        $display("%m: the indexed read's bypass test differs from the compare of its address"); $stop;
    end
`endif
`ifdef VERILATOR
    always_ff @(posedge clk) if (!reset && cfgStep != 2'd0 && (validD || validE)) begin
        $display("%m: an op is under way while the configuration is written"); $stop;
    end
`endif
    always_ff @(posedge clk)
        if (wrEn) begin
            rfA[wrAddr] <= wrData;
            rfB[wrAddr] <= wrData;
            rfX[wrAddr] <= wrData;
        end
    wire [8:0] rdAddrA = stall ? ra : fA(instrD);
    wire [8:0] rdAddrB = stall ? rb : fB(instrD);
    always_ff @(posedge clk) begin
        rdA  <= rfA[rdAddrA];
        rdB  <= rfB[rdAddrB];
        wReg <= wrAddr;
        wVal <= wrData;
        wValMA <= wrData[35:0];
        wValMB <= wrData[35:0];
    end

    // fwdSel: next clock's E instruction is the one read above; next clock's M is E if it goes (a
    // writing op), and next clock's W is this clock's register-file write. Worked out for both read
    // addresses (E's again on a stall, else D's) and picked by stall, so stall is the last select.
    wire mNextGo = eLive && eWrM;
    wire [8:0] dA = fA(instrD), dB = fB(instrD), dD = fD(instrD);
    // suHit: an op naming register r in a, b or d (d but a store's: the unit keeps their order), or
    // reading copy X (LDX, STX, EMIT: the register is a sum)
    function automatic logic suHit(input logic [5:0] op, input logic [8:0] fa, fb, fd, r);
        suHit = fa == r || fb == r || (!isSt(op) && fd == r) || op == LDX || op == STX || op == EMIT;
    endfunction

    // ---- the registers with a reset ------------------------------------------------------------------
    wire [10:0] entryPc = io_entry == 2'd0 ? 11'(GEO_ENTRY_INIT) :
                          io_entry == 2'd1 ? 11'(GEO_ENTRY_CLEAR) : 11'(GEO_ENTRY_UPLOAD);
    wire        startNow = io_start && !running && cfgStep == 2'd0;
    always_ff @(posedge clk)
        if (reset) begin
            running   <= 1'b0;
            cfgStep   <= '0;
            pcSeq     <= '0;
            brPending <= 1'b0;
            validD    <= 1'b0;
            validE    <= 1'b0;
            instrE    <= '0;
            mValid    <= 1'b0;
            mInstr    <= '0;
            mWrites   <= 1'b0;
            mAccOp    <= 1'b0;
            wValid    <= 1'b0;
            acc       <= '0;
            mulOp     <= '0;
            accOp     <= '0;
            {selMA, selMB, selWA, selWB, zeroA, zeroB} <= '0;
            brFwd     <= 1'b0;
            suHaz     <= 1'b0;
            bypX      <= 1'b0;
            retSp     <= '0;
            waiting   <= 1'b0;
        end else begin
            // held at the first word of a polygon with none in the link
            waiting   <= !FRONT && eLive && o == GET && imm[0] && !lk_valid && !suHaz;
            brPending <= goNotMc && taken;
            mValid    <= eGo;
            if (eGo) mInstr <= instrE;
            mWrites   <= eGo && (aluWrites || mcWrites);
            mulOp     <= '0;
            accOp     <= '0;
            mAccOp    <= 1'b0;
            if (eGo)
                case (o)
                    MUL:       begin mulOp <= 2'd1; mAccOp <= 1'b1; end
                    MAC:       begin mulOp <= 2'd2; mAccOp <= 1'b1; end
                    MSB:       begin mulOp <= 2'd3; mAccOp <= 1'b1; end
                    LDA:       begin accOp <= 2'd1; mAccOp <= 1'b1; end
                    ADA, ADAV: begin accOp <= 2'd2; mAccOp <= 1'b1; end
                    ASHL:      begin accOp <= 2'd3; mAccOp <= 1'b1; end
                    default: ;
                endcase
            acc    <= accNext;
            wValid <= wrEn;
            bypX   <= wrEnP && xHit && wrAddrP != 0;
            // M's next result: E's op if it goes, or the store in U2 (never both: portHaz)
            selMA  <= stall ? suV2 && suD2 == ra : (mNextGo && d == dA) || (suV2 && suD2 == dA);
            selMB  <= stall ? suV2 && suD2 == rb : (mNextGo && d == dB) || (suV2 && suD2 == dB);
            // a clock: in it E holds, M's result moves to W, and selWA or selWB is set for it
            brFwd  <= stall ? suV2 && waitsFor(o, suD2, ra, rb) :
                      (mNextGo && d != 0 && waitsFor(dOp, d, dA, dB)) || (suV2 && waitsFor(dOp, suD2, dA, dB));
            // the unit next clock: U2 holds U1's store, U1 the one E issues now
            suHaz  <= stall ? suV1 && suHit(o, ra, rb, d, suD1) :
                      (suV1 && suHit(dOp, dA, dB, dD, suD1)) || (eLive && eSt && d != 0 && suHit(dOp, dA, dB, dD, d));
            selWA  <= wrEnP && (stall ? wrAddrP == ra : wrAddrP == dA);
            selWB  <= wrEnP && (stall ? wrAddrP == rb : wrAddrP == dB);
            zeroA  <= stall ? ra == 0 : dA == 0;
            zeroB  <= stall ? rb == 0 || oneBr(o) : dB == 0 || oneBr(dOp);
            if (goNotMc && o == JAL) retSp <= retSp + 2'd1;
            if (goNotMc && o == RET) retSp <= retSp - 2'd1;
            if (goNotMc && o == HALT) running <= 1'b0;
            // the pc
            if (!stall) begin
                validD <= running;
                pcSeq  <= fetch + 11'd1;
                validE <= validD && !brPending;
                instrE <= instrD;
            end
            if (startNow) begin
                pcSeq   <= entryPc;
                validD  <= 1'b0;
                validE  <= 1'b0;
                retSp   <= '0;
                running <= 1'b1;
                if (io_entry == 2'd0) cfgStep <= 2'd1;
            end
            if (cfgStep == 2'd1) cfgStep <= 2'd2;
            if (cfgStep == 2'd2) cfgStep <= 2'd0;
        end
    always_ff @(posedge clk)
        if (!stall) begin
            pcD <= fetch;
            pcE <= pcD;
        end

    // ---- the vertex ROM stream: VSEEK restarts it at a word; reads run ahead, replies in order ------
    generate
    if (FRONT) begin : g_front
        logic        seeked;
        logic [25:0] vReq;                      // the next beat's first word to request
        logic  [5:0] vDrop;                     // replies still owed to an older seek
        logic  [5:0] vOut;                      // requests in flight
        logic  [1:0] vSkip;                     // words of the head beat already used
        // VSEEK acts a clock after it leaves E, and the stream's word is held back on that clock: from E's
        // branch decision through goNotMc into vSkip's enable it missed clk3d by 0.46 ns (ae913c1 seed 2)
        logic        seek;
        logic [25:0] seekW;
        always_ff @(posedge clk) begin
            seek  <= !reset && goNotMc && o == VSEEK;
            seekW <= a[25:0];
        end
        logic  [4:0] fifoAvail;
        logic        fifoPopValid;
        logic [63:0] fifoPopPayload;
        wire         room = fifoAvail > vOut[4:0];
        // a request goes out through a register. One held there is already counted in vOut, so a seek's
        // vDrop covers it.
        wire         reqValid = seeked && room && !seek;
        wire  [27:0] reqPayload = io_vBase + 28'({vReq[25:2], 3'b000});
        logic        reqRValid;
        logic [27:0] reqRData;
        wire         reqReady = io_vRd_ready || !reqRValid;
        wire         reqFire = reqValid && reqReady;
        assign io_vRd_valid   = reqRValid;
        assign io_vRd_payload = reqRData;
        assign vWordValid     = fifoPopValid && !seek;
        assign vWord          = W'(fifoPopPayload[16 * vSkip +: 16]);
        wire         vWordFire = vWordValid && vWordReady;
        always_ff @(posedge clk)
            if (reset) begin
                seeked    <= 1'b0;
                vDrop     <= '0;
                vOut      <= '0;
                vSkip     <= '0;
                reqRValid <= 1'b0;
            end else begin
                if (reqReady) reqRValid <= reqValid;
                vOut <= vOut + 6'(reqFire) - 6'(io_vData_valid);
                if (io_vData_valid && vDrop != 0) vDrop <= vDrop - 6'd1;
                if (vWordFire) vSkip <= vSkip + 2'd1;
                if (seek) begin
                    seeked <= 1'b1;
                    vSkip  <= seekW[1:0];
                    vDrop  <= vOut - 6'(io_vData_valid);
                end
            end
        always_ff @(posedge clk) begin
            if (reqReady) reqRData <= reqPayload;
            if (reqFire) vReq <= vReq + 26'd4;
            if (seek) vReq <= {seekW[25:2], 2'b00};
        end

        hng64_geo_fifo u_vfifo (
            .clk(clk), .reset(reset), .flush(seek),
            .push_valid(io_vData_valid && vDrop == 0 && !seek), .push_payload(io_vData_payload),
            .pop_valid(fifoPopValid), .pop_ready(vWordFire && vSkip == 2'd3), .pop_payload(fifoPopPayload),
            .availability(fifoAvail));
        // the link: a word a clock through a register
        logic        pushV;
        logic [47:0] pushD;
        always_ff @(posedge clk) begin
            pushV <= !reset && goNotMc && ePut;
            pushD <= o == PUT ? a : imm[0] ? 48'(attrBits[66:31]) : 48'(attrBits[30:0]);
        end
        assign lk_push  = pushV;
        assign lk_wdata = pushD;
        assign lk_take  = 1'b0;
    end else begin : g_back
        assign io_vRd_valid   = 1'b0;
        assign io_vRd_payload = '0;
        assign vWordValid     = lk_valid;
        assign vWord          = lk_rdata;
        assign lk_take        = vWordReady;
        assign lk_push        = 1'b0;
        assign lk_wdata       = '0;
    end
    endgenerate

    // ---- the triangle out: three records of x, y, z, 1/w, light/w, u/w, v/w and the attributes -----
    assign io_tri_valid          = triValid;
    assign io_tri_payload_v_0_0  = tV00;
    assign io_tri_payload_v_0_1  = tV01;
    assign io_tri_payload_v_1_0  = tV10;
    assign io_tri_payload_v_1_1  = tV11;
    assign io_tri_payload_v_2_0  = tV20;
    assign io_tri_payload_v_2_1  = tV21;
    assign io_tri_payload_neg    = tNeg;
    assign io_tri_payload_p0_v_0 = tP0_0;
    assign io_tri_payload_p0_v_1 = tP0_1;
    assign io_tri_payload_p0_v_2 = tP0_2;
    assign io_tri_payload_p0_v_3 = tP0_3;
    assign io_tri_payload_p0_v_4 = tP0_4;
    assign io_tri_payload_dx_v_0 = tDx_0;
    assign io_tri_payload_dx_v_1 = tDx_1;
    assign io_tri_payload_dx_v_2 = tDx_2;
    assign io_tri_payload_dx_v_3 = tDx_3;
    assign io_tri_payload_dx_v_4 = tDx_4;
    assign io_tri_payload_dy_v_0 = tDy_0;
    assign io_tri_payload_dy_v_1 = tDy_1;
    assign io_tri_payload_dy_v_2 = tDy_2;
    assign io_tri_payload_dy_v_3 = tDy_3;
    assign io_tri_payload_dy_v_4 = tDy_4;
    assign io_tri_payload_attr   = tAttr;

endmodule

// The vertex words' FIFO: 16 beats, the read registered (a pop is out the clock after its address),
// the occupancy against the last beat popped. As SpinalHDL's StreamFifo, which it was.
module hng64_geo_fifo (
    input  wire         clk,
    input  wire         reset,
    input  wire         flush,
    input  wire         push_valid,
    input  wire  [63:0] push_payload,
    output wire         pop_valid,
    input  wire         pop_ready,
    output wire  [63:0] pop_payload,
    output wire   [4:0] availability
);
    logic [63:0] ram [0:15];
    logic  [4:0] pushPtr, popPtr, popReg;
    logic        rValid;
    logic [63:0] rdata;
    wire         full  = ((pushPtr ^ popReg) ^ 5'h10) == 5'h0;
    wire         empty = pushPtr == popPtr;
    wire  [4:0]  occupancy = pushPtr - popReg;
    wire         doPush = push_valid && !full;
    wire         genReady = pop_ready || !rValid;   // the address stage moves when its slot frees
    wire         doPop = !empty && genReady;
    assign pop_valid    = rValid;
    assign pop_payload  = rdata;
    assign availability = 5'h10 - occupancy;
    always_ff @(posedge clk) begin
        if (doPush) ram[pushPtr[3:0]] <= push_payload;
        if (doPop) rdata <= ram[popPtr[3:0]];
    end
    always_ff @(posedge clk)
        if (reset) begin
            pushPtr <= '0;
            popPtr  <= '0;
            rValid  <= 1'b0;
            popReg  <= '0;
        end else begin
            if (doPush) pushPtr <= pushPtr + 5'd1;
            if (doPop) popPtr <= popPtr + 5'd1;
            if (genReady) rValid <= !empty;
            if (rValid && pop_ready) popReg <= popPtr;
            if (flush) begin
                pushPtr <= '0;
                popPtr  <= '0;
                rValid  <= 1'b0;
                popReg  <= '0;
            end
        end
endmodule

// The words between the engines: 512, the head in a register. `room` goes at 500 words, a clock after
// they are there; the front sees it a clock later still, with its word of that clock and the one before
// on their way, so 505 is the most there are.
module hng64_geo_link (
    input  wire         clk,
    input  wire         reset,
    input  wire         push,
    input  wire  [47:0] wdata,
    output logic        room,
    output wire   [9:0] used,               // words not yet taken, one being pushed counted
    output logic        valid,
    output logic [47:0] rdata,
    input  wire         take
);
    (* ramstyle = "M10K, no_rw_check" *) logic [47:0] ram [0:511];
    logic [9:0] w, rd, n;
    wire        next = (take || !valid) && w != rd;     // written on an earlier clock
    assign used = n + 10'(push);
    always_ff @(posedge clk) begin
        if (push) ram[w[8:0]] <= wdata;
`ifdef VERILATOR
        if (!reset && push && w - rd == 10'd512) begin $display("%m: a word into a full link"); $stop; end
`endif
        if (next) rdata <= ram[rd[8:0]];
        if (reset) begin
            w     <= '0;
            rd    <= '0;
            n     <= '0;
            valid <= 1'b0;
            room  <= 1'b0;
        end else begin
            if (push) w <= w + 10'd1;
            if (next) rd <= rd + 10'd1;
            if (next) valid <= 1'b1;
            else if (take) valid <= 1'b0;
            n    <= n + 10'(push) - 10'(take);
            room <= n < 10'd500;
        end
    end
endmodule

`default_nettype wire
