`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// REGISTER FILE
//
// 32 x 32-bit registers
// 3 asynchronous read ports, 1 synchronous write port
// (port 3 reads the rd register: accumulator of the custom 'mac')
// x0 is hardwired to zero
//
// LOW-POWER (4): REGISTER-FILE WRITE GATING  (LOW_POWER = 1)
//   Every register x1..x31 has its own clock gate. A register only
//   gets a clock edge in the cycle it is written, so per instruction
//   at most 32 of the 992 flip-flops are clocked instead of all 992.
//   (cg_en = mlpctl.CG_EN; with cg_en = 0 every register is clocked
//    every cycle, as in a normal register file.)
//   FPGA synthesis: the per-register gate becomes the flip-flop clock
//   enable (CE pin) - the FPGA form of fine-grained clock gating.
//
// FAULT TOLERANCE: SEC-DED ECC  (ECC = 1)
//   Every register stores 7 check bits (checks[]) next to its 32 data
//   bits (Hsiao (39,32) code, secded.vh). Each read port decodes:
//     * no error         -> data as stored
//     * single-bit error -> corrected data (corrN = 1)
//     * double-bit error -> uncorrectable  (uncN = 1) -> the CPU raises
//                           exception 25 if the instruction uses that port
//   SCRUBBING: a correctable error seen on read port 1 (else port 2) is
//   written back corrected in a cycle where the write port is free, so a
//   single upset cannot grow into a double error later. 'scrub' pulses
//   for every repair (counted in CSR meccorr).
// ============================================================

module reg_file #(

    parameter LOW_POWER = 1,
    parameter ECC       = 1

) (

    input  wire        clk,
    input  wire        reset,
    input  wire        cg_en,
    input  wire [4:0]  rs1,
    input  wire [4:0]  rs2,
    input  wire [4:0]  rd,
    input  wire [31:0] write_data,
    input  wire        RegWrite,
    output wire [31:0] read_data1,
    output wire [31:0] read_data2,
    input  wire [4:0]  rs3,
    output wire [31:0] read_data3,

    // ECC status of the three read ports
    output wire        unc1,
    output wire        unc2,
    output wire        unc3,
    output wire        scrub               // a corrected register is written back

);

`include "secded.vh"

reg [31:0] registers [0:31];
reg [6:0]  checks    [0:31];               // ECC check bits (ECC = 1)

integer i;

// ------------------------------------------------------------
// Read ports with SEC-DED decode
// ------------------------------------------------------------
wire [31:0] raw1 = registers[rs1], raw2 = registers[rs2], raw3 = registers[rs3];
wire [6:0]  syn1 = ecc_syndrome(raw1, checks[rs1]);
wire [6:0]  syn2 = ecc_syndrome(raw2, checks[rs2]);
wire [6:0]  syn3 = ecc_syndrome(raw3, checks[rs3]);

wire err1 = ECC && rs1 != 5'd0 && syn1 != 7'd0;
wire err2 = ECC && rs2 != 5'd0 && syn2 != 7'd0;
wire err3 = ECC && rs3 != 5'd0 && syn3 != 7'd0;

wire corr1 = err1 && ecc_single(syn1);
wire corr2 = err2 && ecc_single(syn2);

wire [31:0] fix1 = err1 ? ecc_correct(raw1, syn1) : raw1;
wire [31:0] fix2 = err2 ? ecc_correct(raw2, syn2) : raw2;
wire [31:0] fix3 = err3 ? ecc_correct(raw3, syn3) : raw3;

assign unc1 = err1 && !ecc_single(syn1);
assign unc2 = err2 && !ecc_single(syn2);
assign unc3 = err3 && !ecc_single(syn3);

assign read_data1 = (rs1 == 5'd0) ? 32'b0 : fix1;
assign read_data2 = (rs2 == 5'd0) ? 32'b0 : fix2;
assign read_data3 = (rs3 == 5'd0) ? 32'b0 : fix3;

// ------------------------------------------------------------
// Write port: normal write, else scrub of a corrected register
// ------------------------------------------------------------
wire        normal_wr = RegWrite && (rd != 5'd0);

assign scrub = !reset && !normal_wr && (corr1 || corr2);

wire [4:0]  wr_addr = normal_wr ? rd         : (corr1 ? rs1  : rs2);
wire [31:0] wr_data = normal_wr ? write_data : (corr1 ? fix1 : fix2);
wire        wr_en   = normal_wr || scrub;

generate

    if (LOW_POWER == 0) begin : rf_plain

        always @(posedge clk) begin
            if (reset) begin
                for (i = 0; i < 32; i = i + 1) begin
                    registers[i] <= 32'b0;
                    checks[i]    <= 7'b0;
                end
            end
            else if (wr_en) begin
                registers[wr_addr] <= wr_data;
                checks[wr_addr]    <= ecc_check(wr_data);
            end
        end

    end

    else begin : rf_gated

        genvar r;

        always @(posedge clk)
            if (reset) begin
                registers[0] <= 32'b0;
                checks[0]    <= 7'b0;
            end

        for (r = 1; r < 32; r = r + 1) begin : reg_x

            wire we = reset || (wr_en && wr_addr == r);

`ifdef SYNTHESIS
            always @(posedge clk)
                if (we) begin
                    registers[r] <= reset ? 32'b0 : wr_data;
                    checks[r]    <= reset ? 7'b0  : ecc_check(wr_data);
                end
`else
            wire rclk;

            clock_gate #(.ENABLE(1)) cg (
                .clk  (clk),
                .en   (!cg_en || we),
                .gclk (rclk)
            );

            always @(posedge rclk)
                if (we) begin
                    registers[r] <= reset ? 32'b0 : wr_data;
                    checks[r]    <= reset ? 7'b0  : ecc_check(wr_data);
                end
`endif

        end

    end

endgenerate

endmodule
