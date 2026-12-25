`timescale 1ns / 1ps

// ============================================================
// DATA MEMORY (RAM)
//
// 32-bit words, byte-write strobes (for SB / SH / SW),
// synchronous write, combinational read.
//
// LOW-POWER (7): GATE_READ = 1 -> the read port is only active when
// re = 1 (a load); otherwise it outputs 0 and does not switch.
//
// FAULT TOLERANCE: SEC-DED ECC  (ECC = 1)
//   Every word stores 7 check bits (checks[]), Hsiao (39,32) code.
//   * load            : single-bit error corrected on the fly and the
//                       corrected word written back (scrubbing)
//   * byte / half store: read-modify-write - the old word is corrected,
//                       the new bytes merged, new check bits computed
//   * full-word store : new data + check bits (old errors overwritten)
//   * uncorrectable (double-bit) error on a load or a byte/half store:
//                       chk_unc = 1 -> the CPU raises exception 26
//   chk_addr / chk_unc is a separate check port driven straight from the
//   address (no dependency on the trap logic -> no combinational loop).
//
//   ERROR INJECTION (self-test of the ECC by software, CSR meccinj):
//   inject = 01 / 10 flips 1 / 2 data bits of the word written by the
//   next store, so firmware can verify correction and detection.
// ============================================================

module data_mem #(

    parameter DEPTH     = 1024,               // words (4 KB)
    parameter GATE_READ = 0,
    parameter ECC       = 0

) (

    input  wire        clk,
    input  wire        we,
    input  wire        re,                    // read port enable (power gating)
    input  wire        load,                  // a real load is performed (scrubbing)
    input  wire [3:0]  wstrb,
    input  wire [31:0] addr,
    input  wire [31:0] write_data,
    output wire [31:0] read_data,

    // ECC
    input  wire [31:0] chk_addr,              // address of the current access (from the ALU)
    output wire        chk_unc,               // uncorrectable error in that word
    input  wire [1:0]  inject,                // flip 1 / 2 bits on this store
    output wire        corrected              // a corrected word was used this cycle

);

`include "secded.vh"

localparam AW = $clog2(DEPTH);

reg [31:0] memory [0:DEPTH-1];
reg [6:0]  checks [0:DEPTH-1];

wire [AW-1:0] index = addr[AW+1:2];

integer i;

initial begin
    for (i = 0; i < DEPTH; i = i + 1) begin
        memory[i] = 32'b0;
        checks[i] = 7'b0;                     // check bits of 0 are 0
    end
end

// ------------------------------------------------------------
// Read port with SEC-DED decode
// ------------------------------------------------------------
wire [31:0] raw  = memory[index];
wire [6:0]  syn  = ecc_syndrome(raw, checks[index]);
wire        err  = ECC && syn != 7'd0;
wire        sgl  = err && ecc_single(syn);
wire [31:0] fix  = err ? ecc_correct(raw, syn) : raw;

assign read_data = (GATE_READ && !re) ? 32'b0 : fix;

// check port (uncorrectable error at the access address)
wire [AW-1:0] cidx = chk_addr[AW+1:2];
wire [6:0]    csyn = ecc_syndrome(memory[cidx], checks[cidx]);
assign chk_unc = ECC && csyn != 7'd0 && !ecc_single(csyn);

// ------------------------------------------------------------
// Write: merge the new bytes into the (corrected) old word
// ------------------------------------------------------------
wire [31:0] merged = { wstrb[3] ? write_data[31:24] : fix[31:24],
                       wstrb[2] ? write_data[23:16] : fix[23:16],
                       wstrb[1] ? write_data[15:8]  : fix[15:8],
                       wstrb[0] ? write_data[7:0]   : fix[7:0] };

wire [31:0] flip = (ECC && inject == 2'b01) ? 32'h0000_0001 :
                   (ECC && inject == 2'b10) ? 32'h0000_0003 : 32'h0;

wire partial = we && (wstrb != 4'b1111);

assign corrected = sgl && (load || partial);

always @(posedge clk) begin
    if (we) begin
        if (ECC) begin
            memory[index] <= merged ^ flip;           // injected error: data bits flipped
            checks[index] <= ecc_check(merged);       //   after the check bits are computed
        end
        else begin
            if (wstrb[0]) memory[index][7:0]   <= write_data[7:0];
            if (wstrb[1]) memory[index][15:8]  <= write_data[15:8];
            if (wstrb[2]) memory[index][23:16] <= write_data[23:16];
            if (wstrb[3]) memory[index][31:24] <= write_data[31:24];
        end
    end
    else if (load && sgl) begin                       // scrub: write the corrected word back
        memory[index] <= fix;
        checks[index] <= ecc_check(fix);
    end
end

endmodule
