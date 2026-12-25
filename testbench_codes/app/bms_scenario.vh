// ============================================================
// BMS SCENARIO  -  8-cell EV battery pack, 14 measurement steps
// Shared by the cell-monitor model and the testbench checker.
//
//   step 0,1   standby (no current)
//   step 2     precharge (small current)
//   step 3..6  drive (discharge -5 A); cell 7 drifts low (imbalance)
//   step 7..10 charge (+4 A); cell 3 drifts high -> over-voltage
//   step 9     cell 3 crosses 4200 mV (over-voltage)
//   step 10    2nd consecutive OV -> BMS opens the contactor (FAULT)
//   step 11,12 fault latched, pack isolated
//   step 13    voltages relaxed
//
// Voltages in mV, current in mA (signed, + = charge), temperature 0.1 C.
// ============================================================

localparam BMS_STEPS = 14;
localparam BMS_CELLS = 8;

function integer bms_cell;                // cell i voltage (mV) at this step
    input integer step, i;
    integer base, v;
    begin
        if (step < 2)       base = 3700;
        else if (step == 2) base = 3700;
        else if (step < 7)  base = 3700 - 50 * (step - 2);
        else if (step < 11) base = 3700 + 150 * (step - 6);
        else if (step == 11) base = 4180;
        else if (step == 12) base = 4180;
        else                base = 4100;
        v = base;
        if (step >= 3 && step < 7 && i == 7) v = v - 60;
        if (step >= 7 && step <= 12 && i == 3)
            v = v + ((step < 11) ? 90 * (step - 6) : 70);
        if (step == 11 && i == 3) v = 4250;
        if (step == 12 && i == 3) v = 4230;
        bms_cell = v;
    end
endfunction

function integer bms_curr;                // pack current (mA, signed)
    input integer step;
    begin
        if (step < 2)       bms_curr = 0;
        else if (step == 2) bms_curr = 500;
        else if (step < 7)  bms_curr = -5000;
        else if (step < 11) bms_curr = 4000;
        else                bms_curr = 0;
    end
endfunction

function integer bms_temp;                // pack temperature (0.1 C)
    input integer step;
    bms_temp = 250 + 8 * step;
endfunction
