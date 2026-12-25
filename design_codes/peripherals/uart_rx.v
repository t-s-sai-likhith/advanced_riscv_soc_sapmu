`timescale 1ns / 1ps

// ============================================================
// UART RECEIVER  (8N1)
//
//  * 2-flop synchronizer on rx (asynchronous input)
//  * start bit is re-checked at its middle: a short glitch
//    on the line is ignored (false-start rejection)
//  * every data bit is sampled at the middle of the bit
//  * stop bit = 0  -> frame_error pulse, byte discarded
//
// Baud rate comes from the baud_div input (same register as
// the transmitter), not from a hard-coded constant.
// ============================================================

module uart_rx (

    input  wire        clk,
    input  wire        rst_n,

    input  wire        enable,
    input  wire [15:0] baud_div,       // clock cycles per bit (>= 2)

    input  wire        rx,

    output reg  [7:0]  data,
    output reg         data_valid,     // 1-cycle pulse: byte received
    output reg         frame_error     // 1-cycle pulse: bad stop bit

);

localparam IDLE  = 2'd0;
localparam START = 2'd1;
localparam DATA  = 2'd2;
localparam STOP  = 2'd3;

reg        rx_meta, rx_sync;
reg [1:0]  state;
reg [2:0]  bit_idx;
reg [7:0]  shift;
reg [15:0] baud_cnt;

// ------------------------------------------------------------
// Synchronizer (rx idles high)
// ------------------------------------------------------------

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rx_meta <= 1'b1;
        rx_sync <= 1'b1;
    end
    else begin
        rx_meta <= rx;
        rx_sync <= rx_meta;
    end
end

// ------------------------------------------------------------
// Receive state machine
// ------------------------------------------------------------

always @(posedge clk or negedge rst_n) begin

    if (!rst_n) begin
        state       <= IDLE;
        bit_idx     <= 0;
        shift       <= 0;
        baud_cnt    <= 0;
        data        <= 0;
        data_valid  <= 1'b0;
        frame_error <= 1'b0;
    end

    else begin

        data_valid  <= 1'b0;
        frame_error <= 1'b0;

        case (state)

            IDLE: begin
                baud_cnt <= 0;
                if (enable && !rx_sync)            // falling edge = start bit
                    state <= START;
            end

            // wait half a bit, then confirm the start bit is still low
            START: begin
                if (baud_cnt == (baud_div >> 1) - 1) begin
                    baud_cnt <= 0;
                    bit_idx  <= 0;
                    state    <= rx_sync ? IDLE : DATA;
                end
                else
                    baud_cnt <= baud_cnt + 1'b1;
            end

            // sample in the middle of each data bit (LSB first)
            DATA: begin
                if (baud_cnt == baud_div - 1) begin
                    baud_cnt       <= 0;
                    shift[bit_idx] <= rx_sync;
                    if (bit_idx == 3'd7)
                        state <= STOP;
                    else
                        bit_idx <= bit_idx + 1'b1;
                end
                else
                    baud_cnt <= baud_cnt + 1'b1;
            end

            // middle of the stop bit must be 1
            STOP: begin
                if (baud_cnt == baud_div - 1) begin
                    baud_cnt <= 0;
                    state    <= IDLE;
                    if (rx_sync) begin
                        data       <= shift;
                        data_valid <= 1'b1;
                    end
                    else
                        frame_error <= 1'b1;
                end
                else
                    baud_cnt <= baud_cnt + 1'b1;
            end

        endcase

    end

end

endmodule
