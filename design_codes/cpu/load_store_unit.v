`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// LOAD / STORE UNIT
//
// Store path : places byte/half/word data on the correct
//              byte lanes and generates byte strobes.
// Load path  : selects the addressed byte/half from the
//              32-bit read word and sign/zero extends it.
// Also flags misaligned accesses (trap, no bus access).
//
//   addr[1:0]   byte lane    SB strobe   SH strobe
//      00        [7:0]         0001        0011
//      01        [15:8]        0010        (misaligned)
//      10        [23:16]       0100        1100
//      11        [31:24]       1000        (misaligned)
// ============================================================

module load_store_unit (

    input  wire [31:0] addr,
    input  wire [2:0]  funct3,
    input  wire [31:0] store_data,     // rs2

    input  wire        MemRead,
    input  wire        MemWrite,

    input  wire [31:0] bus_rdata,

    output reg  [31:0] bus_wdata,
    output reg  [3:0]  bus_wstrb,

    output reg  [31:0] load_data,

    output wire        misaligned_load,
    output wire        misaligned_store

);

// ============================================================
// ALIGNMENT CHECK
// ============================================================

wire misaligned = (funct3[1:0] == 2'b01 && addr[0]) ||          // half
                  (funct3[1:0] == 2'b10 && addr[1:0] != 2'b00); // word

assign misaligned_load  = MemRead  && misaligned;
assign misaligned_store = MemWrite && misaligned;


// ============================================================
// STORE DATA + BYTE STROBES
// ============================================================

always @(*) begin

    case (funct3[1:0])

        2'b00: begin                                    // SB
            bus_wdata = {4{store_data[7:0]}};
            bus_wstrb = 4'b0001 << addr[1:0];
        end

        2'b01: begin                                    // SH
            bus_wdata = {2{store_data[15:0]}};
            bus_wstrb = addr[1] ? 4'b1100 : 4'b0011;
        end

        default: begin                                  // SW
            bus_wdata = store_data;
            bus_wstrb = 4'b1111;
        end

    endcase

end


// ============================================================
// LOAD DATA EXTRACTION + EXTENSION
// ============================================================

wire [31:0] shifted = bus_rdata >> {addr[1:0], 3'b000};

always @(*) begin

    case (funct3)

        `F3_BYTE:   load_data = {{24{shifted[7]}},  shifted[7:0]};   // LB
        `F3_HALF:   load_data = {{16{shifted[15]}}, shifted[15:0]};  // LH
        `F3_BYTE_U: load_data = {24'b0, shifted[7:0]};               // LBU
        `F3_HALF_U: load_data = {16'b0, shifted[15:0]};              // LHU
        default:    load_data = bus_rdata;                           // LW

    endcase

end

endmodule
