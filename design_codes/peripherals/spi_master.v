`timescale 1ns / 1ps

// ============================================================
// SPI MASTER CORE  -  8-bit, MSB first, all 4 SPI modes
//
//   CPOL = idle level of SCLK
//   CPHA = 0 : data is sampled on the LEADING  edge,
//              changed  on the TRAILING edge (first bit is
//              placed on MOSI before the first edge)
//   CPHA = 1 : data is changed on the LEADING  edge,
//              sampled  on the TRAILING edge
//
//   Mode 0 = CPOL 0 / CPHA 0  (most common: sample on rising)
//
// Timing: one SCLK half-period = clk_div clock cycles.
// A transfer is 16 SCLK edges plus half a period of CS hold
// time before cs_n goes high again.
// ============================================================

module spi_master (

    input  wire       clk,
    input  wire       rst_n,

    input  wire       cpol,
    input  wire       cpha,
    input  wire [7:0] clk_div,       // half period in clk cycles (0 -> 1)

    input  wire       start,         // 1-cycle pulse, ignored while busy
    input  wire [7:0] tx_byte,
    output reg  [7:0] rx_byte,
    output reg        busy,
    output reg        done,          // 1-cycle pulse at end of transfer

    output reg        sclk,
    output reg        mosi,
    input  wire       miso,
    output reg        cs_active      // 1 while the transfer is running

);

wire [7:0] half_period = (clk_div == 8'd0) ? 8'd1 : clk_div;

reg  [7:0] div_cnt;
reg  [4:0] edge_cnt;                 // 0..16
reg  [7:0] tx_shift;
reg  [2:0] bit_idx;                  // current bit (7 -> 0)

wire tick     = (div_cnt == half_period - 1);
wire leading  = (edge_cnt[0] == 1'b0);   // the edge about to happen

always @(posedge clk or negedge rst_n) begin

    if (!rst_n) begin
        busy      <= 1'b0;
        done      <= 1'b0;
        sclk      <= 1'b0;
        mosi      <= 1'b0;
        cs_active <= 1'b0;
        div_cnt   <= 0;
        edge_cnt  <= 0;
        tx_shift  <= 0;
        rx_byte   <= 0;
        bit_idx   <= 0;
    end

    else begin

        done <= 1'b0;

        if (!busy) begin

            sclk <= cpol;                      // idle level follows CPOL

            if (start) begin
                busy      <= 1'b1;
                cs_active <= 1'b1;
                tx_shift  <= tx_byte;
                bit_idx   <= 3'd7;
                edge_cnt  <= 0;
                div_cnt   <= 0;
                if (!cpha)
                    mosi <= tx_byte[7];        // CPHA 0: data before 1st edge
            end

        end

        else if (tick) begin

            div_cnt <= 0;

            if (edge_cnt == 5'd16) begin       // CS hold time elapsed
                busy      <= 1'b0;
                cs_active <= 1'b0;
                done      <= 1'b1;
            end

            else begin

                sclk     <= ~sclk;
                edge_cnt <= edge_cnt + 1'b1;

                if (cpha == 1'b0) begin
                    if (leading)
                        rx_byte[bit_idx] <= miso;          // sample
                    else if (bit_idx != 0) begin
                        bit_idx <= bit_idx - 1'b1;          // shift out next
                        mosi    <= tx_shift[bit_idx - 1'b1];
                    end
                end

                else begin
                    if (leading)
                        mosi <= tx_shift[bit_idx];          // shift out
                    else begin
                        rx_byte[bit_idx] <= miso;          // sample
                        if (bit_idx != 0)
                            bit_idx <= bit_idx - 1'b1;
                    end
                end

            end

        end

        else
            div_cnt <= div_cnt + 1'b1;

    end

end

endmodule
