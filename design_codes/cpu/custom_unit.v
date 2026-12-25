`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// CUSTOM INSTRUCTION UNIT  -  application-specific instructions
//
// Opcode custom-0 (0001011, reserved by RISC-V for extensions),
// R-type format:  funct7 | rs2 | rs1 | funct3 | rd | 0001011
//
//   funct3 funct7  instruction            operation
//   000    0000000 mac   rd, rs1, rs2     rd = rd + rs1 * rs2   (low 32 bits)
//   001    0000000 crc16 rd, rs1, rs2     rd = CRC-16/MODBUS update of crc rs1[15:0]
//                                              with the byte rs2[7:0] (poly 0xA001)
//   010    0000000 isqrt rd, rs1          rd = floor(sqrt(rs1))  (unsigned, 17 cycles)
//   011    000000u min / minu rd,rs1,rs2  rd = smaller  (u = 1: unsigned compare)
//   100    000000u max / maxu rd,rs1,rs2  rd = larger   (u = 1: unsigned compare)
//
// mac, crc16, min, max finish in one cycle. isqrt computes one result
// bit per cycle (16 iterations) and holds 'stall' until the result is
// ready, exactly like a slow bus access - interrupts wait until it
// completes.
//
// Why these instructions? They are the inner loops of the two
// applications: RMS vibration (mac + isqrt), Modbus telemetry frames
// (crc16), alarm limits / cell min-max search (min / max).
//
// LOW-POWER (LOW_POWER = 1):
//   * operand isolation: every function block only sees its operands
//     when its own instruction executes (the 32x32 multiplier, the CRC
//     network and the comparators are otherwise frozen at 0)
//   * clock gating: the isqrt registers only get a clock while an
//     isqrt is running
// ============================================================

module custom_unit #(

    parameter LOW_POWER = 1

) (

    input  wire        clk,
    input  wire        reset,
    input  wire        cg_en,          // fine-grained clock gating on
    input  wire        iso_en,         // operand isolation on

    input  wire        valid,          // a custom instruction is in the datapath
    input  wire [2:0]  funct3,
    input  wire        funct7_0,       // min/max: 1 = unsigned
    input  wire [31:0] a,              // rs1
    input  wire [31:0] b,              // rs2
    input  wire [31:0] c,              // rd (accumulator for mac)
    input  wire        trap_taken,     // instruction cancelled this cycle

    output reg  [31:0] result,
    output wire        stall           // isqrt still computing

);

localparam F_MAC   = 3'b000;
localparam F_CRC16 = 3'b001;
localparam F_ISQRT = 3'b010;
localparam F_MIN   = 3'b011;
localparam F_MAX   = 3'b100;

wire iso = (LOW_POWER != 0) && iso_en;

wire do_mac   = valid && funct3 == F_MAC;
wire do_crc   = valid && funct3 == F_CRC16;
wire do_isqrt = valid && funct3 == F_ISQRT;
wire do_cmp   = valid && (funct3 == F_MIN || funct3 == F_MAX);

// ------------------------------------------------------------
// Operand isolation: unused function blocks get constant inputs
// ------------------------------------------------------------
wire [31:0] mac_a = (iso && !do_mac) ? 32'b0 : a;
wire [31:0] mac_b = (iso && !do_mac) ? 32'b0 : b;
wire [31:0] mac_c = (iso && !do_mac) ? 32'b0 : c;
wire [15:0] crc_a = (iso && !do_crc) ? 16'b0 : a[15:0];
wire [7:0]  crc_b = (iso && !do_crc) ? 8'b0  : b[7:0];
wire [31:0] cmp_a = (iso && !do_cmp) ? 32'b0 : a;
wire [31:0] cmp_b = (iso && !do_cmp) ? 32'b0 : b;
wire [31:0] sq_a  = (iso && !do_isqrt) ? 32'b0 : a;

// ------------------------------------------------------------
// MAC: 32 x 32 multiplier + adder (FPGA: DSP48 slices)
// ------------------------------------------------------------
wire [31:0] mac_result = mac_c + mac_a * mac_b;

// ------------------------------------------------------------
// CRC-16/MODBUS, one byte per instruction (8 unrolled bit steps)
// ------------------------------------------------------------
reg [15:0] crc;
integer    k;

always @(*) begin
    crc = crc_a ^ {8'b0, crc_b};
    for (k = 0; k < 8; k = k + 1)
        crc = crc[0] ? ((crc >> 1) ^ 16'hA001) : (crc >> 1);
end

// ------------------------------------------------------------
// MIN / MAX (signed or unsigned)
// ------------------------------------------------------------
wire a_less = funct7_0 ? (cmp_a < cmp_b) : ($signed(cmp_a) < $signed(cmp_b));
wire [31:0] min_result = a_less ? cmp_a : cmp_b;
wire [31:0] max_result = a_less ? cmp_b : cmp_a;

// ------------------------------------------------------------
// ISQRT: digit-by-digit square root, one result bit per cycle
//   cycle 0      : first iteration straight from rs1 (stall)
//   cycles 1..15 : iterations 2..16 from the registers (stall)
//   cycle 16     : result ready, instruction retires
// ------------------------------------------------------------
reg  [31:0] sq_op;           // remainder
reg  [31:0] sq_res;          // partial root
reg  [3:0]  sq_cnt;
reg         sq_busy;         // iterations 2..16 in progress
reg         sq_done;         // result ready

wire [31:0] op_in  = sq_busy ? sq_op  : sq_a;
wire [31:0] res_in = sq_busy ? sq_res : 32'b0;
wire [3:0]  cnt_in = sq_busy ? sq_cnt : 4'd0;
wire [31:0] one    = 32'h4000_0000 >> {cnt_in, 1'b0};
wire [31:0] trial  = res_in + one;
wire        fits   = (op_in >= trial);
wire [31:0] op_nx  = fits ? op_in - trial : op_in;
wire [31:0] res_nx = fits ? (res_in >> 1) + one : (res_in >> 1);

wire sq_start = do_isqrt && !sq_busy && !sq_done && !trap_taken;

// no stall when the instruction is cancelled by a trap in its first cycle:
// the PC must move to the trap handler (the isqrt does not start)
assign stall = do_isqrt && !sq_done && !trap_taken;

// isqrt registers only clocked while an isqrt runs (or on reset)
wire sq_clk;

clock_gate #(

    .ENABLE (LOW_POWER)

) sq_cg (

    .clk  (clk),
    .en   (!cg_en || reset || do_isqrt || sq_busy || sq_done),
    .gclk (sq_clk)

);

always @(posedge sq_clk) begin

    if (reset) begin
        sq_busy <= 1'b0;
        sq_done <= 1'b0;
        sq_cnt  <= 4'd0;
        sq_op   <= 32'b0;
        sq_res  <= 32'b0;
    end

    else if (sq_done)
        sq_done <= 1'b0;                     // result taken this cycle

    else if (sq_start || sq_busy) begin
        sq_op  <= op_nx;
        sq_res <= res_nx;
        sq_cnt <= cnt_in + 4'd1;
        if (cnt_in == 4'd15) begin
            sq_busy <= 1'b0;
            sq_done <= 1'b1;
        end
        else
            sq_busy <= 1'b1;
    end

end

// ------------------------------------------------------------
// Result
// ------------------------------------------------------------
always @(*) begin
    case (funct3)
        F_MAC:   result = mac_result;
        F_CRC16: result = {16'b0, crc};
        F_ISQRT: result = sq_res;
        F_MIN:   result = min_result;
        F_MAX:   result = max_result;
        default: result = 32'b0;
    endcase
end

endmodule
