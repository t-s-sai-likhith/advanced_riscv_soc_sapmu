`timescale 1ns / 1ps

// ============================================================
// GATEWAY MODEL  -  the plant controller on the other end of the UART
//
// Receive side (node -> gateway), 8N1, bit time BIT_NS:
//   * prints every line with a time stamp (to "out": console + log file)
//   * frames "$....*HHHH": checks the CRC-16/MODBUS of the characters
//     between '$' and '*' (HHHH = 4 hex digits)
//   * splits the frame into comma-separated fields (numbers parsed,
//     also negative) and stores the telemetry of "$VIB" frames
// Transmit side (gateway -> node): task send_line("...") sends a
// command line followed by '\n'.
// ============================================================

module app_gateway #(

    parameter BIT_NS = 160

) (

    input  wire rx,                     // from the node's uart_tx
    output reg  tx                      // to the node's uart_rx

);

// output channel: the parent bench sets gw.out = tb_out (console + its log file)
integer    out = 1;

reg  [7:0] line [0:127];
integer    len = 0;
reg  [7:0] ch;
integer    b, i;

// ---------------- results ----------------
integer n_frames = 0, n_bad_crc = 0, n_lines = 0;
integer n_vib = 0;
integer v_seq [0:31], v_state [0:31], v_rms [0:31], v_peak [0:31], v_crest [0:31];
integer v_temp [0:31], v_rate [0:31], v_flags [0:31];
time    v_time [0:31];
// BMS frames
integer n_bms = 0;
integer b_step [0:31], b_soc [0:31], b_vmin [0:31], b_vmax [0:31], b_imbal [0:31];
integer b_curr [0:31], b_temp [0:31], b_bal [0:31], b_flags [0:31];
reg [7:0] b_state [0:31];
time    b_time [0:31];
reg     got_ecc = 0;
integer ecc_val = -1;
reg     got_boot = 0, got_estop = 0, got_ack_warn = 0, got_nak = 0, got_sec = 0;
reg     got_stat = 0, got_sum = 0, done = 0, hijacked = 0;
integer ack_value = -1, sec_count = -1, sum_sleep = -1, sum_periods = -1;
integer estop_seq = -1;
// SAPMU variants: $PMU,<seq>,<mode>,<flags>  $PMS,<trans>,<kN>,<kW>,<kC>
//                 $UNC,<mcause>,<mode>       $OVF,<n>
integer n_pmu = 0;
integer p_seq [0:31], p_mode [0:31], p_flags [0:31];
time    p_time [0:31];
reg     got_pms = 0, got_unc = 0, got_ovf = 0;
integer pms_trans = -1, pms_kn = -1, pms_kw = -1, pms_kc = -1;
integer unc_cause = -1, unc_mode = -1, ovf_val = -1;

// ---------------- helpers ----------------
function [15:0] crc_step;
    input [15:0] crc;
    input [7:0]  d;
    integer k;
    reg [15:0] r;
    begin
        r = crc ^ d;
        for (k = 0; k < 8; k = k + 1)
            r = r[0] ? ((r >> 1) ^ 16'hA001) : (r >> 1);
        crc_step = r;
    end
endfunction

function integer hexval;
    input [7:0] c;
    hexval = (c >= "0" && c <= "9") ? c - "0" :
             (c >= "A" && c <= "F") ? c - "A" + 10 : 0;
endfunction

function is_word;                       // line[1..] starts with the 3/4-letter word w
    input [8*5-1:0] w;
    input integer   n;
    integer j;
    begin
        is_word = 1;
        for (j = 0; j < n; j = j + 1)
            if (line[1 + j] !== w[8*(n-1-j) +: 8]) is_word = 0;
    end
endfunction

integer fld [0:9], nf, star, pos, val, neg, digits;
reg [15:0] crc;
reg [7:0]  state_ch;

task handle_line;
    begin
        n_lines = n_lines + 1;
        $fwrite(out, "  [%t] NODE> ", $time);
        for (i = 0; i < len - 1; i = i + 1) $fwrite(out, "%c", line[i]);
        if (len >= 4 && line[0] == "D" && line[1] == "O" && line[2] == "N" && line[3] == "E")
            done = 1;
        if (len >= 8 && line[0] == "H" && line[1] == "I" && line[2] == "J")
            hijacked = 1;
        if (line[0] == "$") begin
            // ---- CRC ----
            star = -1;
            crc  = 16'hFFFF;
            for (i = 1; i < len && star < 0; i = i + 1)
                if (line[i] == "*") star = i;
                else crc = crc_step(crc, line[i]);
            n_frames = n_frames + 1;
            if (star < 0 || ((hexval(line[star+1]) << 12) | (hexval(line[star+2]) << 8) |
                             (hexval(line[star+3]) << 4) | hexval(line[star+4])) != crc) begin
                n_bad_crc = n_bad_crc + 1;
                $fwrite(out, "   <CRC BAD>");
            end
            else
                $fwrite(out, "   <CRC OK>");
            // ---- fields (after the first comma) ----
            nf = 0; val = 0; neg = 0; digits = 0; state_ch = 0;
            for (pos = 1; pos < ((star > 0) ? star : len); pos = pos + 1) begin
                if (line[pos] == ",") begin
                    if (pos > 4 && nf < 10) begin fld[nf] = neg ? -val : val; nf = nf + 1; end
                    val = 0; neg = 0; digits = 0;
                end
                else if (line[pos] == "-")
                    neg = 1;
                else if (line[pos] >= "0" && line[pos] <= "9") begin
                    val = val * 10 + (line[pos] - "0");
                    digits = digits + 1;
                end
                else if (nf == 1 && line[pos] >= "A" && line[pos] <= "Z")
                    state_ch = line[pos];                         // VIB state letter
            end
            if (nf < 10) begin fld[nf] = neg ? -val : val; nf = nf + 1; end
            // ---- frame types ----
            if (is_word("VIB", 3) && n_vib < 32) begin
                v_seq[n_vib]   = fld[0];
                v_state[n_vib] = (state_ch == "N") ? 0 : (state_ch == "W") ? 1 : (state_ch == "C") ? 2 : -1;
                v_rms[n_vib]   = fld[2];
                v_peak[n_vib]  = fld[3];
                v_crest[n_vib] = fld[4];
                v_temp[n_vib]  = fld[5];
                v_rate[n_vib]  = fld[6];
                v_flags[n_vib] = fld[7];
                v_time[n_vib]  = $time;
                n_vib = n_vib + 1;
            end
            else if (is_word("BMS", 3) && n_bms < 32) begin
                b_step[n_bms]  = fld[0];
                b_state[n_bms] = state_ch;
                b_soc[n_bms]   = fld[2];
                b_vmin[n_bms]  = fld[3];
                b_vmax[n_bms]  = fld[4];
                b_imbal[n_bms] = fld[5];
                b_curr[n_bms]  = fld[6];
                b_temp[n_bms]  = fld[7];
                b_bal[n_bms]   = fld[8];
                b_flags[n_bms] = fld[9];
                b_time[n_bms]  = $time;
                n_bms = n_bms + 1;
            end
            else if (is_word("PMU", 3) && n_pmu < 32) begin
                p_seq[n_pmu] = fld[0]; p_mode[n_pmu] = fld[1]; p_flags[n_pmu] = fld[2];
                p_time[n_pmu] = $time;
                n_pmu = n_pmu + 1;
            end
            else if (is_word("PMS", 3))   begin got_pms = 1; pms_trans = fld[0]; pms_kn = fld[1];
                                                pms_kw = fld[2]; pms_kc = fld[3]; end
            else if (is_word("UNC", 3))   begin got_unc = 1; unc_cause = fld[0]; unc_mode = fld[1]; end
            else if (is_word("OVF", 3))   begin got_ovf = 1; ovf_val = fld[0]; end
            else if (is_word("ECC", 3))   begin got_ecc = 1; ecc_val = fld[0]; end
            else if (is_word("BOOT", 4))  got_boot = 1;
            else if (is_word("ESTOP", 5)) begin got_estop = 1; estop_seq = fld[1]; end   // "$ESTOP,seq": fld[0] = word
            else if (is_word("ACK", 3))   begin got_ack_warn = 1; ack_value = fld[1]; end
            else if (is_word("NAK", 3))   got_nak = 1;
            else if (is_word("SEC", 3))   begin got_sec = 1; sec_count = fld[0]; end
            else if (is_word("STAT", 4))  got_stat = 1;
            else if (is_word("SUM", 3))   begin got_sum = 1; sum_periods = fld[0]; sum_sleep = fld[1]; end
        end
        $fdisplay(out, "");
        len = 0;
    end
endtask

// ---------------- receiver ----------------
always begin
    @(negedge rx);
    #(BIT_NS / 2);
    for (b = 0; b < 8; b = b + 1) begin
        #(BIT_NS);
        ch[b] = rx;
    end
    #(BIT_NS);
    if (ch == 8'h0D) ;                              // ignore CR
    else begin
        if (len < 128) begin
            line[len] = ch;
            len = len + 1;
        end
        if (ch == 8'h0A) begin
            if (len <= 1) len = 0;
            else handle_line;
        end
    end
end

// ---------------- transmitter ----------------
initial tx = 1'b1;

task send_byte;
    input [7:0] c;
    integer j;
    begin
        tx = 1'b0;
        #(BIT_NS);
        for (j = 0; j < 8; j = j + 1) begin
            tx = c[j];
            #(BIT_NS);
        end
        tx = 1'b1;
        #(BIT_NS);
    end
endtask

task send_line;                         // string, MSB = first character
    input [8*24-1:0] s;
    integer j;
    reg started;
    begin
        $fdisplay(out, "  [%t] GATEWAY> %0s", $time, s);
        started = 0;
        for (j = 23; j >= 0; j = j - 1)
            if (s[8*j +: 8] != 8'h00) begin
                send_byte(s[8*j +: 8]);
                started = 1;
            end
        send_byte(8'h0A);
    end
endtask

endmodule
