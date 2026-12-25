`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// 32-BIT TIMER  -  APB slave
//
//   0x00 LOAD      RW  reload value. Writing it also loads VALUE.
//   0x04 VALUE     R   current count
//   0x08 CTRL      RW  [0] enable  [1] auto_reload  [2] irq_en
//   0x0C STATUS    R/W1C [0] expired
//   0x10 PRESCALE  RW  count once every (PRESCALE + 1) clocks
//
// Operation (enable = 1), once per prescaled tick:
//   VALUE != 0  ->  VALUE = VALUE - 1
//   VALUE == 0  ->  expired = 1, then
//                   auto_reload ? VALUE = LOAD  (periodic)
//                               : enable = 0    (one-shot)
//
//   Period = (LOAD + 1) * (PRESCALE + 1) clock cycles
//   irq    = irq_en & expired   (level, held until W1C clear)
//
// ADAPTIVE SAMPLING PERIOD (SAPMU):  CTRL[3] ADAPT
//   With ADAPT = 1 and a valid period from the SAPMU (adapt_valid), the
//   period comes from the SAPMU mode (mapnper / mapwper) instead of LOAD,
//   at three well-defined points:
//     (a) start : a CTRL write that turns EN from 0 to 1 loads VALUE
//     (b) reload: an auto-reload expiry loads VALUE
//     (c) escalation (adapt_escalate pulse, mode became more urgent):
//         VALUE = min(VALUE, period), so a pending long interval ends early
//   LOAD keeps its value and stays fully readable / writable. Priority in
//   one cycle: countdown/reload < escalation < APB register write.
//   ADAPT = 0 (reset), or no valid period: original timer, cycle for cycle.
// ============================================================

module timer_apb (

    // APB slave
    input  wire        PCLK,
    input  wire        PRESETn,
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [11:0] PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,
    output wire        PSLVERR,

    // Interrupt
    output wire        irq,

    // SAPMU sampling period (tie to 0 if unused)
    input  wire [31:0] adapt_period,
    input  wire        adapt_valid,
    input  wire        adapt_escalate

);

assign PREADY  = 1'b1;
assign PSLVERR = 1'b0;

wire wr = PSEL && PENABLE && PWRITE;

reg [31:0] load_reg;
reg [31:0] value_reg;
reg [3:0]  ctrl_reg;
reg        expired;
reg [31:0] prescale_reg;
reg [31:0] pre_cnt;

wire enable      = ctrl_reg[`TIMER_CTRL_EN];
wire auto_reload = ctrl_reg[`TIMER_CTRL_RELOAD];
wire tick        = enable && (pre_cnt == prescale_reg);

wire adapt       = ctrl_reg[`TIMER_CTRL_ADAPT] && adapt_valid;
wire [31:0] reload_value = adapt ? adapt_period : load_reg;

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn) begin
        load_reg     <= 32'b0;
        value_reg    <= 32'b0;
        ctrl_reg     <= 4'b0;
        expired      <= 1'b0;
        prescale_reg <= 32'b0;
        pre_cnt      <= 32'b0;
    end

    else begin

        // -------- prescaler --------
        if (!enable || tick)
            pre_cnt <= 32'b0;
        else
            pre_cnt <= pre_cnt + 1'b1;

        // -------- countdown --------
        if (tick) begin
            if (value_reg != 32'b0)
                value_reg <= value_reg - 1'b1;
            else begin
                expired <= 1'b1;
                if (auto_reload)
                    value_reg <= reload_value;
                else
                    ctrl_reg[`TIMER_CTRL_EN] <= 1'b0;
            end
        end

        // -------- SAPMU escalation: shorten the running interval --------
        if (adapt && adapt_escalate && enable && value_reg > adapt_period)
            value_reg <= adapt_period;

        // -------- register writes (override the countdown) --------
        if (wr) begin
            case (PADDR)
                `TIMER_LOAD: begin
                    load_reg  <= PWDATA;
                    value_reg <= PWDATA;
                end
                `TIMER_CTRL: begin
                    ctrl_reg <= PWDATA[3:0];
                    pre_cnt  <= 32'b0;
                    if (PWDATA[`TIMER_CTRL_EN] && !enable &&
                        PWDATA[`TIMER_CTRL_ADAPT] && adapt_valid)
                        value_reg <= adapt_period;     // (a) adaptive start
                end
                `TIMER_STATUS:   if (PWDATA[0]) expired <= 1'b0;
                `TIMER_PRESCALE: prescale_reg <= PWDATA;
                default: ;
            endcase
        end

    end

end

always @(*) begin

    case (PADDR)
        `TIMER_LOAD:     PRDATA = load_reg;
        `TIMER_VALUE:    PRDATA = value_reg;
        `TIMER_CTRL:     PRDATA = {28'b0, ctrl_reg};
        `TIMER_STATUS:   PRDATA = {31'b0, expired};
        `TIMER_PRESCALE: PRDATA = prescale_reg;
        default:         PRDATA = 32'b0;
    endcase

end

assign irq = ctrl_reg[`TIMER_CTRL_IE] && expired;

endmodule
