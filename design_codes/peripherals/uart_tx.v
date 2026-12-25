`timescale 1ns / 1ps

// ============================================================
// UART TRANSMITTER  (8 data bits, no parity, 1 stop bit: 8N1)
//
// Frame on tx (idle high):  start(0) D0 D1 ... D7 stop(1)
// Each bit lasts baud_div clock cycles.
// Takes a new byte from the FIFO whenever it is idle.
// ============================================================

module uart_tx (

    input  wire        clk,
    input  wire        rst_n,

    input  wire        enable,
    input  wire [15:0] baud_div,       // clock cycles per bit (>= 2)

    input  wire        data_valid,     // FIFO not empty
    input  wire [7:0]  data,
    output reg         data_pop,       // 1-cycle pulse: byte taken

    output reg         tx,
    output wire        busy

);

localparam IDLE = 1'b0;
localparam SEND = 1'b1;

reg        state;
reg [9:0]  shift;          // {stop, data[7:0], start}
reg [3:0]  bit_cnt;        // 0..9
reg [15:0] baud_cnt;

assign busy = (state == SEND);

always @(posedge clk or negedge rst_n) begin

    if (!rst_n) begin
        state    <= IDLE;
        shift    <= 10'h3FF;
        bit_cnt  <= 0;
        baud_cnt <= 0;
        tx       <= 1'b1;
        data_pop <= 1'b0;
    end

    else begin

        data_pop <= 1'b0;

        case (state)

            IDLE: begin
                tx <= 1'b1;
                if (enable && data_valid) begin
                    shift    <= {1'b1, data, 1'b0};
                    data_pop <= 1'b1;
                    bit_cnt  <= 0;
                    baud_cnt <= 0;
                    tx       <= 1'b0;              // start bit begins now
                    state    <= SEND;
                end
            end

            SEND: begin
                if (baud_cnt == baud_div - 1) begin
                    baud_cnt <= 0;
                    if (bit_cnt == 4'd9) begin     // stop bit finished
                        state <= IDLE;
                        tx    <= 1'b1;
                    end
                    else begin
                        bit_cnt <= bit_cnt + 1'b1;
                        tx      <= shift[bit_cnt + 1];
                    end
                end
                else
                    baud_cnt <= baud_cnt + 1'b1;
            end

        endcase

    end

end

endmodule
