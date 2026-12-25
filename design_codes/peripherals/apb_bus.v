`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// APB BUS  =  CPU-to-APB bridge (APB master) + address decoder
//
// CPU side: the data-bus port of cpu_top (ext_*). The CPU holds
// address / data / we / re stable until cpu_ready = 1, so the
// bridge does not need to latch anything.
//
// APB transfer (AMBA APB3/APB4):
//
//   cycle      :   T0 (SETUP)    T1 (ACCESS)   ... until PREADY
//   PSEL[n]    :   1             1
//   PENABLE    :   0             1
//   cpu_ready  :   0             PREADY of the selected slave
//
// So a zero-wait-state slave completes in 2 cycles; a slave that
// holds PREADY low simply adds wait cycles (the CPU stalls).
//
// Address decode (each slave gets 4 KB):
//   0x4000_0000 UART | 0x4000_1000 SPI | 0x4000_2000 GPIO
//   0x4000_3000 TIMER | 0x4000_4000 INTC
// Any other address: no slave is selected, the access completes
// immediately with cpu_error = 1 and read data 0.
// ============================================================

module apb_bus #(

    parameter NUM_SLAVES = `NUM_APB_SLAVES

) (

    input  wire                     PCLK,
    input  wire                     PRESETn,

    // -------------------- CPU side ---------------------------
    input  wire [31:0]              cpu_addr,
    input  wire [31:0]              cpu_wdata,
    input  wire [3:0]               cpu_wstrb,
    input  wire                     cpu_we,
    input  wire                     cpu_re,
    output reg  [31:0]              cpu_rdata,
    output reg                      cpu_ready,
    output reg                      cpu_error,

    // -------------------- APB master side --------------------
    output wire [31:0]              PADDR,
    output wire [31:0]              PWDATA,
    output wire [3:0]               PSTRB,
    output wire                     PWRITE,
    output wire                     PENABLE,
    output wire [NUM_SLAVES-1:0]    PSEL,
    input  wire [32*NUM_SLAVES-1:0] PRDATA,     // slave n at [32n+31 : 32n]
    input  wire [NUM_SLAVES-1:0]    PREADY,
    input  wire [NUM_SLAVES-1:0]    PSLVERR

);

localparam IDLE   = 1'b0;
localparam ACCESS = 1'b1;

reg state;

wire req = cpu_we || cpu_re;

// ------------------------------------------------------------
// Address decoder
// ------------------------------------------------------------

wire [3:0] slave_idx = cpu_addr[15:12];
wire       hit       = (cpu_addr[31:16] == 16'h4000) && (slave_idx < NUM_SLAVES);

// ------------------------------------------------------------
// APB outputs
// ------------------------------------------------------------

assign PADDR   = cpu_addr;
assign PWDATA  = cpu_wdata;
assign PSTRB   = cpu_we ? cpu_wstrb : 4'b0000;
assign PWRITE  = cpu_we;
assign PENABLE = (state == ACCESS);
assign PSEL    = ((state == ACCESS) || (req && hit)) ? ({{(NUM_SLAVES-1){1'b0}}, 1'b1} << slave_idx)
                                                     : {NUM_SLAVES{1'b0}};

// ------------------------------------------------------------
// Response back to the CPU
// ------------------------------------------------------------

always @(*) begin

    cpu_ready = 1'b0;
    cpu_error = 1'b0;
    cpu_rdata = 32'b0;

    if (state == IDLE) begin
        if (req && !hit) begin                 // unmapped address
            cpu_ready = 1'b1;
            cpu_error = 1'b1;
        end
    end
    else begin                                 // ACCESS
        cpu_ready = PREADY[slave_idx];
        cpu_error = PREADY[slave_idx] && PSLVERR[slave_idx];
        cpu_rdata = PRDATA[32*slave_idx +: 32];
    end

end

// ------------------------------------------------------------
// State machine
// ------------------------------------------------------------

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn)
        state <= IDLE;

    else case (state)

        IDLE:   if (req && hit)          state <= ACCESS;   // SETUP happened this cycle
        ACCESS: if (PREADY[slave_idx])   state <= IDLE;

    endcase

end

endmodule
