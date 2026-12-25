`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// SAPMU - SAFETY-AWARE ADAPTIVE POWER AND RELIABILITY MANAGEMENT UNIT
//
// Always-on block inside cpu_power_ctrl (free-running clock). It turns
// the static, software-programmed power settings of mlpctl into a
// RISK-AWARE policy with three operating modes:
//
//   NORMAL   (0)  configurable reduced core rate (DIV_N), WFI sleep allowed,
//                 normal sampling period (mapnper)
//   WARNING  (1)  faster core rate (DIV_W, never slower than NORMAL),
//                 WFI sleep only if WARN_SLEEP = 1, warning sampling period
//   CRITICAL (2)  full core rate (DIV = 0), WFI does NOT sleep unless
//                 CRIT_SLEEP = 1 (a sleeping core is woken on entry),
//                 warning sampling period
//
// Priority: CRITICAL > WARNING > NORMAL. The mode is a pure function of
// the sticky event flags and the software risk level:
//
//   CRITICAL  if  ECC_UNC | SEC | ESTOP  (hardware, sticky)   or RISK = 2
//   WARNING   if  ECC_WARN                (hardware, sticky)   or RISK = 1
//   NORMAL    otherwise
//
// so a hardware critical event always overrides any software risk value,
// and software can only leave CRITICAL by acknowledging the hardware flags
// (mapack) AND lowering RISK. A flag whose source is still active (e.g.
// the e-stop pin still pending in the GPIO) is set again in the same cycle
// as the acknowledge: set wins over clear, no event is lost.
//
// THIS UNIT DOES NOT HANDLE FAULTS. The ECC exceptions (25 / 26), the
// shadow-stack exception (24), PMP faults and interrupts are generated
// by the CPU exactly as before; this unit only OBSERVES them (pulses from
// the datapath) and changes clock-rate / sleep / sampling policy.
//
// EVENT CAPTURE: ECC and security events come from the core and are only
// valid on a core clock edge (core_en = 1); they are qualified with core_en
// so a held combinational signal is counted once even with the clock
// divider active, and registered once (cevt_q) before they are used, so the
// CPU's single-cycle path does not extend into this unit (1 clock latency). safety_evt is a level from the always-on domain (GPIO
// pins selected by GPIO_SAFE) and is captured in every cycle, also while
// the core sleeps.
//
// ECC WARNING POLICY: corrected single-bit errors (register-file scrub,
// corrected DMEM word) are counted (8-bit, saturating). ECC_WARN is set
// when the count reaches ECC_THR (0 = policy off). The count restarts at
// the end of every window of ECC_WIN x 16 clock cycles (ECC_WIN = 0: no
// window, the count runs until ECC_WARN is acknowledged). A write to
// mapcfg restarts the window, so its phase is defined by software.
//
// CSRs (custom machine range, all unused before this unit):
//   0x7C3 mapctl  RW [0] EN  [1] LOCK  [3:2] RISK (3 is stored as 2)
//                    LOCK = 1: EN, LOCK, mapcfg, mapnper, mapwper frozen
//                    until reset (RISK and mapack stay writable)
//   0x7C4 mapcfg  RW [1:0] DIV_N  [3:2] DIV_W  [4] WARN_SLEEP  [5] CRIT_SLEEP
//                    [15:8] ECC_THR  [31:16] ECC_WIN        reset 0x0000_0010
//   0x7C5 mapnper RW normal sampling period (timer reload value)
//   0x7C6 mapwper RW warning / critical sampling period
//   0x7C7 mapack  W1 [0] ECC_WARN [1] ECC_UNC [2] SEC [3] ESTOP  (reads 0)
//   0xFC9 mapstat RO [1:0] mode  [3:2] effective DIV  [4] sleep allowed
//                    [5] EN  [6] LOCK  [7] safety_evt (live)
//                    [11:8] flags  [15:12] last transition reason
//                    [23:16] ECC correction count in the current window
//   0xFCA mapcycn RO clock cycles in NORMAL   (while EN = 1)
//   0xFCB mapcycw RO clock cycles in WARNING
//   0xFCC mapcycc RO clock cycles in CRITICAL
//   0xFCD maptrans RO number of mode transitions
//
// Transition reason codes: 1 RISK=1, 2 ECC_WARN, 3 RISK=2, 4 ECC_UNC,
//   5 SEC, 6 ESTOP, 7 back to NORMAL (acknowledged / risk lowered),
//   8 back to NORMAL because the unit was disabled.
//
// EN = 0 (reset): mode NORMAL, the effective DIV is mlpctl.DIV, sleep is
// allowed - the original low-power CPU, cycle for cycle. Flags and the
// ECC window are held at 0 while EN = 0.
//
// ENABLE = 0 builds no unit (CSRs do not exist, outputs = pass-through).
// ============================================================

module adaptive_power_ctrl #(

    parameter ENABLE = 1

) (

    input  wire        clk,                 // free-running clock
    input  wire        reset,
    input  wire        core_en,             // core clock edge in this cycle

    // ---------------- CSR port (writes valid on core edges) ----------------
    input  wire [11:0] csr_addr,
    input  wire        csr_we,
    input  wire [31:0] csr_wdata,
    output wire        csr_hit,
    output reg  [31:0] csr_rdata,

    // ---------------- events from the core (valid when core_en = 1) -------
    input  wire        ecc_corr_rf,         // register-file word corrected (scrub)
    input  wire        ecc_corr_mem,        // corrected DMEM word used
    input  wire        ecc_unc,             // exception 25 / 26 taken
    input  wire        sec_fault,           // shadow-stack violation committed

    // ---------------- always-on domain ----------------
    input  wire        safety_evt,          // urgent safety event pending (level)
    input  wire [1:0]  lp_div,              // mlpctl.DIV (used while EN = 0)

    // ---------------- policy outputs ----------------
    output wire        active,              // EN = 1
    output wire [1:0]  mode,
    output wire [1:0]  div_eff,             // core clock = clk / 2^div_eff
    output wire        sleep_allow,         // WFI may stop the core clock
    output wire        wake_req,            // wake a sleeping core now
    output wire [31:0] period,              // recommended timer reload value
    output wire        period_valid,
    output wire        escalate             // 1-cycle pulse: mode became more urgent

);

localparam [1:0] M_NORMAL   = 2'd0;
localparam [1:0] M_WARNING  = 2'd1;
localparam [1:0] M_CRITICAL = 2'd2;

localparam [11:0] A_CTL   = 12'h7C3;
localparam [11:0] A_CFG   = 12'h7C4;
localparam [11:0] A_NPER  = 12'h7C5;
localparam [11:0] A_WPER  = 12'h7C6;
localparam [11:0] A_ACK   = 12'h7C7;
localparam [11:0] A_STAT  = 12'hFC9;
localparam [11:0] A_CYCN  = 12'hFCA;
localparam [11:0] A_CYCW  = 12'hFCB;
localparam [11:0] A_CYCC  = 12'hFCC;
localparam [11:0] A_TRANS = 12'hFCD;

localparam [31:0] CFG_RESET = 32'h0000_0010;     // WARN_SLEEP = 1

generate
if (ENABLE == 0) begin : no_sapmu

    assign csr_hit      = 1'b0;
    assign active       = 1'b0;
    assign mode         = M_NORMAL;
    assign div_eff      = lp_div;
    assign sleep_allow  = 1'b1;
    assign wake_req     = 1'b0;
    assign period       = 32'b0;
    assign period_valid = 1'b0;
    assign escalate     = 1'b0;

    always @(*) csr_rdata = 32'b0;

end
else begin : sapmu

    // ---------------- registers ----------------
    reg         en, lock;
    reg  [1:0]  risk;
    reg  [31:0] cfg;
    reg  [31:0] nper, wper;
    reg  [3:0]  flags;                      // [0] ECC_WARN [1] ECC_UNC [2] SEC [3] ESTOP
    reg  [7:0]  corr_cnt;
    reg  [19:0] win_cnt;
    reg  [1:0]  mode_q;
    reg  [3:0]  reason;
    reg  [31:0] cyc_n, cyc_w, cyc_c, trans;
    reg         esc_q;

    wire [1:0]  div_n      = cfg[1:0];
    wire [1:0]  div_w_raw  = cfg[3:2];
    wire        warn_sleep = cfg[4];
    wire        crit_sleep = cfg[5];
    wire [7:0]  ecc_thr    = cfg[15:8];
    wire [15:0] ecc_win    = cfg[31:16];

    // a warning rate is never slower than the normal rate
    wire [1:0]  div_w      = (div_w_raw > div_n) ? div_n : div_w_raw;

    // ---------------- CSR write decode ----------------
    wire wr     = core_en && csr_we;
    wire wr_ctl = wr && csr_addr == A_CTL;
    wire wr_ack = wr && csr_addr == A_ACK;
    wire [3:0] ack = wr_ack ? csr_wdata[3:0] : 4'b0;

    wire       en_n   = (wr_ctl && !lock) ? csr_wdata[0] : en;
    wire [1:0] risk_w = (csr_wdata[3:2] == 2'd3) ? 2'd2 : csr_wdata[3:2];
    wire [1:0] risk_n = wr_ctl ? risk_w : risk;

    // ---------------- core events: one input register stage ----------------
    // The core events are combinational results of the whole single-cycle
    // datapath (they depend on the trap logic). Registering them here, once,
    // qualified with core_en, keeps that path out of the SAPMU's mode / flag /
    // counter logic (it would otherwise lengthen the CPU's critical path).
    // Cost: the SAPMU reacts one clock later to ECC / security events; the
    // CPU's own exceptions are not affected (they never pass through here).
    reg  [3:0] cevt_q;                      // [0] corr rf [1] corr mem [2] unc [3] sec

    always @(posedge clk)
        cevt_q <= reset ? 4'b0 : {core_en && sec_fault,    core_en && ecc_unc,
                                  core_en && ecc_corr_mem, core_en && ecc_corr_rf};

    // ---------------- ECC correction window ----------------
    wire [1:0] corr_inc = {1'b0, cevt_q[0]} + {1'b0, cevt_q[1]};
    wire       wr_cfg   = wr && csr_addr == A_CFG && !lock;
    wire       win_end  = (ecc_win != 16'd0) && (win_cnt == {ecc_win, 4'h0} - 20'd1);
    wire [8:0] corr_sum = ((ack[0] || win_end) ? 9'd0 : {1'b0, corr_cnt}) + {7'b0, corr_inc};
    wire [7:0] corr_n   = corr_sum[8] ? 8'hFF : corr_sum[7:0];
    wire       warn_set = (ecc_thr != 8'd0) && (corr_n >= ecc_thr);

    // ---------------- sticky flags: set wins over acknowledge ----------------
    wire [3:0] evt = { safety_evt,
                       cevt_q[3],
                       cevt_q[2],
                       warn_set };
    wire [3:0] flags_n = en ? (evt | (flags & ~ack)) : 4'b0;

    // ---------------- mode (priority CRITICAL > WARNING > NORMAL) ----------------
    wire crit_n = (|flags_n[3:1]) || (risk_n == 2'd2);
    wire warn_n = flags_n[0]      || (risk_n == 2'd1);

    wire [1:0] mode_n = !en_n  ? M_NORMAL   :
                        crit_n ? M_CRITICAL :
                        warn_n ? M_WARNING  : M_NORMAL;

    wire [3:0] reason_n =
        (mode_n == M_CRITICAL) ? (flags_n[3] ? 4'd6 : flags_n[1] ? 4'd4 :
                                  flags_n[2] ? 4'd5 : 4'd3) :
        (mode_n == M_WARNING)  ? (flags_n[0] ? 4'd2 : 4'd1) :
                                 (en_n ? 4'd7 : 4'd8);

    always @(posedge clk) begin

        if (reset) begin
            en       <= 1'b0;
            lock     <= 1'b0;
            risk     <= 2'd0;
            cfg      <= CFG_RESET;
            nper     <= 32'b0;
            wper     <= 32'b0;
            flags    <= 4'b0;
            corr_cnt <= 8'b0;
            win_cnt  <= 20'b0;
            mode_q   <= M_NORMAL;
            reason   <= 4'd0;
            cyc_n    <= 32'b0;
            cyc_w    <= 32'b0;
            cyc_c    <= 32'b0;
            trans    <= 32'b0;
            esc_q    <= 1'b0;
        end

        else begin

            // ---- software registers ----
            if (wr_ctl) begin
                risk <= risk_w;
                if (!lock) begin
                    en   <= csr_wdata[0];
                    lock <= csr_wdata[1];
                end
            end
            if (wr && !lock) begin
                if (csr_addr == A_CFG)  cfg  <= {csr_wdata[31:8], 2'b00, csr_wdata[5:0]};
                if (csr_addr == A_NPER) nper <= csr_wdata;
                if (csr_addr == A_WPER) wper <= csr_wdata;
            end

            // ---- events ----
            flags    <= flags_n;
            corr_cnt <= en ? corr_n : 8'b0;
            // a mapcfg write restarts the window (deterministic phase)
            win_cnt  <= (en && ecc_win != 16'd0 && !win_end && !wr_cfg) ? win_cnt + 20'd1 : 20'd0;

            // ---- mode + bookkeeping ----
            mode_q <= mode_n;
            esc_q  <= (mode_n > mode_q);
            if (mode_n != mode_q) begin
                trans  <= trans + 32'd1;
                reason <= reason_n;
            end
            if (en) begin
                case (mode_q)
                    M_NORMAL:  cyc_n <= cyc_n + 32'd1;
                    M_WARNING: cyc_w <= cyc_w + 32'd1;
                    default:   cyc_c <= cyc_c + 32'd1;
                endcase
            end

        end

    end

    // ---------------- policy outputs ----------------
    assign active   = en;
    assign mode     = mode_q;
    assign escalate = esc_q;

    assign div_eff  = !en                    ? lp_div :
                      (mode_q == M_CRITICAL) ? 2'd0   :
                      (mode_q == M_WARNING)  ? div_w  : div_n;

    assign sleep_allow = !en || (mode_q == M_NORMAL) ||
                         (mode_q == M_WARNING  && warn_sleep) ||
                         (mode_q == M_CRITICAL && crit_sleep);

    // a mode that forbids sleep also ends a sleep that began earlier
    assign wake_req = !sleep_allow;

    // the warning period is never longer than the normal one
    wire [31:0] wper_eff = (nper != 32'b0 && wper > nper) ? nper : wper;

    assign period       = (mode_q == M_NORMAL) ? nper : wper_eff;
    assign period_valid = en && (period != 32'b0);

    // ---------------- CSR read ----------------
    assign csr_hit = (csr_addr == A_CTL)  || (csr_addr == A_CFG)  || (csr_addr == A_NPER) ||
                     (csr_addr == A_WPER) || (csr_addr == A_ACK)  || (csr_addr == A_STAT) ||
                     (csr_addr == A_CYCN) || (csr_addr == A_CYCW) || (csr_addr == A_CYCC) ||
                     (csr_addr == A_TRANS);

    always @(*) begin
        case (csr_addr)
            A_CTL:   csr_rdata = {28'b0, risk, lock, en};
            A_CFG:   csr_rdata = cfg;
            A_NPER:  csr_rdata = nper;
            A_WPER:  csr_rdata = wper;
            A_STAT:  csr_rdata = {8'b0, corr_cnt, reason, flags, safety_evt, lock, en,
                                  sleep_allow, div_eff, mode_q};
            A_CYCN:  csr_rdata = cyc_n;
            A_CYCW:  csr_rdata = cyc_w;
            A_CYCC:  csr_rdata = cyc_c;
            A_TRANS: csr_rdata = trans;
            default: csr_rdata = 32'b0;              // mapack reads 0
        endcase
    end

end
endgenerate

endmodule
