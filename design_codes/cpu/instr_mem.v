`timescale 1ns / 1ps

// ============================================================
// INSTRUCTION MEMORY (ROM)
//
// Program is loaded from a .mem file (one 32-bit hex word per
// line), produced by tools/rv32i_asm.py from programs/*.s
//
// In simulation the file can be overridden at run time:
//     xsim ... -testplusarg IMEM=path/to/program.mem
//
// LOW-POWER (7): FETCH GATING (GATE_FETCH = 1)
//   The memory is only read when the PC moves to a new word. While
//   the PC stays the same (bus stall, sleep, clock-divider idle
//   cycles) the read port is disabled and the last word is held in
//   an output register, so the memory array does not switch.
//   (gate_en = 0: every cycle is a read, like a normal ROM.)
// ============================================================

module instr_mem #(

    parameter DEPTH      = 1024,              // words (4 KB)
    parameter INIT_FILE  = "test_rv32i.mem",
    parameter GATE_FETCH = 0

) (

    input  wire        clk,
    input  wire        reset,
    input  wire        gate_en,               // run-time enable of fetch gating
    input  wire [31:0] addr,
    output wire [31:0] instruction

);

localparam AW = $clog2(DEPTH);

reg [31:0] memory [0:DEPTH-1];

integer i;

`ifndef SYNTHESIS
reg [1023:0] plusarg_file;
`endif

initial begin

    // Unused locations = NOP (ADDI x0, x0, 0)
    for (i = 0; i < DEPTH; i = i + 1)
        memory[i] = 32'h00000013;

`ifndef SYNTHESIS
    if ($value$plusargs("IMEM=%s", plusarg_file))
        $readmemh(plusarg_file, memory);
    else
`endif
        $readmemh(INIT_FILE, memory);

end

wire [AW-1:0] index = addr[AW+1:2];

`ifndef SYNTHESIS
integer reads = 0;                            // memory reads (power measurements)
`endif

generate

    if (GATE_FETCH == 0) begin : plain

        // Word addressed, combinational read
        assign instruction = memory[index];

`ifndef SYNTHESIS
        always @(posedge clk) if (!reset) reads = reads + 1;
`endif

    end

    else begin : gated

        reg [AW-1:0] last_index;
        reg [31:0]   last_word;
        reg          valid;

        wire read = !gate_en || !valid || (index != last_index);   // read enable

        always @(posedge clk) begin
            if (reset)
                valid <= 1'b0;
            else if (read) begin
                last_index <= index;
                last_word  <= memory[index];
                valid      <= 1'b1;
            end
        end

        assign instruction = read ? memory[index] : last_word;

`ifndef SYNTHESIS
        always @(posedge clk) if (!reset && read) reads = reads + 1;
`endif

    end

endgenerate

endmodule
