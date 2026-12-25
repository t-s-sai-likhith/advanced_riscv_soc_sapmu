`timescale 1ns / 1ps

// ============================================================
// MOTOR SENSOR MODEL  -  accelerometer + temperature sensor (SPI slave)
//
// SPI mode 0 (CPOL 0, CPHA 0), MSB first, chip select active low.
// One transaction = 3 bytes while CS is low:
//   MOSI : CMD   0x00      0x00
//   MISO : 0x00  DATA_HI   DATA_LO
//   CMD 0x30 : temperature (0.1 C). Starts a new measurement period.
//   CMD 0x31 : next vibration sample of the period (signed, mg)
// The data follow programs' scenario in motor_scenario.vh.
// ============================================================

module motor_sensor_model (
    input  wire sclk,
    input  wire cs_n,
    input  wire mosi,
    output reg  miso
);

`include "motor_scenario.vh"

integer    period  = -1;               // current period (first temp read -> 0)
integer    k       = 0;                // next vibration sample
integer    bitcnt  = 0;
integer    n_temp  = 0, n_vib = 0, n_bad = 0;
reg [7:0]  cmd;
reg [15:0] resp;

initial miso = 1'b0;

always @(negedge cs_n) begin
    bitcnt = 0;
    cmd    = 8'h00;
    miso   = 1'b0;
end

always @(posedge sclk) if (!cs_n) begin           // sample MOSI
    if (bitcnt < 8)
        cmd = {cmd[6:0], mosi};
    bitcnt = bitcnt + 1;
    if (bitcnt == 8) begin                         // command complete
        if (cmd == 8'h30) begin
            period = period + 1;
            k      = 0;
            resp   = scn_temp(period);
            n_temp = n_temp + 1;
        end
        else if (cmd == 8'h31) begin
            resp   = scn_sample(period, k);       // 16-bit two's complement
            k      = k + 1;
            n_vib  = n_vib + 1;
        end
        else begin
            resp   = 16'hDEAD;
            n_bad  = n_bad + 1;
        end
    end
end

always @(negedge sclk) if (!cs_n && bitcnt >= 8) begin   // shift out the answer
    miso = resp[15];
    resp = {resp[14:0], 1'b0};
end

endmodule
