// ============================================================
// MOTOR SCENARIO  -  shared by the sensor model (produces the data)
// and the testbench checker (computes the expected results)
//
// 16 measurement periods of an industrial motor:
//   p 0..3   healthy           vibration amplitude  300 mg  -> RMS ~212
//   p 4..6   bearing wear      amplitude  650 mg            -> RMS ~459
//   p 7..9   severe damage     amplitude 1100 mg            -> RMS ~777
//   p10..15  after repair      amplitude  300 mg
// plus: impact spikes (bearing defect) in p2 and p11,
//       a fast temperature rise (+6.0 C in one period) in p8
//
// Every period the node reads the temperature (1 sample) and
// 32 vibration samples (4 cycles of a sine, 8 samples per cycle).
// Values: vibration in mg (signed), temperature in 0.1 C.
// ============================================================

localparam SCN_PERIODS = 16;
localparam SCN_SAMPLES = 32;

function integer scn_amp;
    input integer p;
    scn_amp = (p < 4) ? 300 : (p < 7) ? 650 : (p < 10) ? 1100 : 300;
endfunction

function integer scn_sine_pm;                 // sin(2*pi*k/8) in 1/1000
    input integer k;
    case (k % 8)
        0: scn_sine_pm = 0;     1: scn_sine_pm = 707;   2: scn_sine_pm = 1000;  3: scn_sine_pm = 707;
        4: scn_sine_pm = 0;     5: scn_sine_pm = -707;  6: scn_sine_pm = -1000; default: scn_sine_pm = -707;
    endcase
endfunction

function integer scn_sample;                  // vibration sample k of period p (mg)
    input integer p, k;
    begin
        scn_sample = (scn_amp(p) * scn_sine_pm(k)) / 1000;
        if (p == 2  && k == 5)  scn_sample = 1800;        // impact
        if (p == 11 && k == 20) scn_sample = -1700;       // impact
    end
endfunction

function integer scn_temp;                    // temperature of period p (0.1 C)
    input integer p;
    case (p)
        0: scn_temp = 650;  1: scn_temp = 652;  2: scn_temp = 655;  3: scn_temp = 657;
        4: scn_temp = 660;  5: scn_temp = 662;  6: scn_temp = 665;  7: scn_temp = 668;
        8: scn_temp = 728;  9: scn_temp = 731;  10: scn_temp = 733; 11: scn_temp = 735;
        12: scn_temp = 737; 13: scn_temp = 738; 14: scn_temp = 739; default: scn_temp = 740;
    endcase
endfunction
