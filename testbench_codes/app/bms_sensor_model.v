`timescale 1ns / 1ps

// ============================================================
// BMS CELL-MONITOR MODEL  -  8-cell analog front end (SPI slave)
//
// SPI mode 0, MSB first, CS active low, 3-byte frame: CMD, then 16-bit data.
//   CMD 0x00..0x07 : cell i voltage (mV)
//   CMD 0x10       : pack current (mA, two's complement)
//   CMD 0x11       : temperature (0.1 C) - ends the round, advances the step
// Data follow bms_scenario.vh.
// ============================================================

module bms_sensor_model (
    input  wire sclk,
    input  wire cs_n,
    input  wire mosi,
    output reg  miso
);

`include "bms_scenario.vh"

integer    step   = 0;
integer    bitcnt = 0;
integer    n_rd   = 0;
reg [7:0]  cmd;
reg [15:0] resp;

initial miso = 1'b0;

always @(negedge cs_n) begin
    bitcnt = 0;
    cmd    = 8'h00;
    miso   = 1'b0;
end

always @(posedge sclk) if (!cs_n) begin
    if (bitcnt < 8)
        cmd = {cmd[6:0], mosi};
    bitcnt = bitcnt + 1;
    if (bitcnt == 8) begin
        n_rd = n_rd + 1;
        if (cmd <= 8'h07)
            resp = bms_cell(step, cmd);
        else if (cmd == 8'h10)
            resp = bms_curr(step);
        else if (cmd == 8'h11)
            resp = bms_temp(step);           // temperature read: end of round
        else
            resp = 16'hDEAD;
    end
end

always @(negedge sclk) if (!cs_n && bitcnt >= 8) begin
    miso = resp[15];
    resp = {resp[14:0], 1'b0};
end

always @(posedge cs_n) begin
    if (cmd == 8'h11)                        // advance after the temperature read
        step = step + 1;
end

endmodule
