`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// PROGRAM COUNTER
//
// Holds the address of the current instruction.
// enable = 0 freezes the PC (used while a slow peripheral
// access is waiting for dbus_ready).
// ============================================================

module pc (

    input  wire        clk,
    input  wire        reset,
    input  wire        enable,

    input  wire [31:0] next_pc,

    output reg  [31:0] current_pc

);

always @(posedge clk) begin

    if (reset)
        current_pc <= `RESET_PC;

    else if (enable)
        current_pc <= next_pc;

end

endmodule
