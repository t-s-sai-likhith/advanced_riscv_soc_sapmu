`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// NEXT-PC MUX (normal program flow)
//
// Trap entry and MRET override this in cpu_datapath.
// ============================================================

module pc_select_mux (

    input  wire [1:0]  PCSelect,
    input  wire        branch_taken,

    input  wire [31:0] pc_plus4,
    input  wire [31:0] branch_target,
    input  wire [31:0] jal_target,
    input  wire [31:0] jalr_target,

    output reg  [31:0] next_pc,
    output reg         pc_redirect     // 1 = control transfer taken

);

always @(*) begin

    pc_redirect = 1'b0;

    case (PCSelect)

        `PC_BRANCH: begin
            next_pc     = branch_taken ? branch_target : pc_plus4;
            pc_redirect = branch_taken;
        end

        `PC_JAL: begin
            next_pc     = jal_target;
            pc_redirect = 1'b1;
        end

        `PC_JALR: begin
            next_pc     = jalr_target;
            pc_redirect = 1'b1;
        end

        default: begin      // PC_PLUS4
            next_pc     = pc_plus4;
        end

    endcase

end

endmodule
