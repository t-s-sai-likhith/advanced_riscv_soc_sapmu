// ============================================================
// SEC-DED ECC  -  Hsiao (39,32) code: 32 data bits + 7 check bits
//
//   * corrects any single-bit error (in data or check bits)
//   * detects  any double-bit error
//
// Every data bit is covered by exactly 3 check bits (odd-weight
// columns), so the syndrome of a single error has odd weight and
// points to the faulty bit; a double error gives an even-weight
// syndrome and is reported as uncorrectable.
// (tables generated and exhaustively checked by Python)
//
// Include INSIDE a module body (the functions belong to that module).
//
//   ecc_check(d)        -> 7 check bits for data d
//   ecc_syndrome(d, c)  -> 0 = no error
//   ecc_correct(d, s)   -> d with the faulty data bit flipped
//   ecc_single(s)       -> 1 = single error (correctable)
// ============================================================

function [6:0] ecc_check;
    input [31:0] d;
    begin
        ecc_check[0] = ^(d & 32'h00007FFF);
        ecc_check[1] = ^(d & 32'h01FF801F);
        ecc_check[2] = ^(d & 32'h7E0781E1);
        ecc_check[3] = ^(d & 32'h8E388E22);
        ecc_check[4] = ^(d & 32'hB2C93244);
        ecc_check[5] = ^(d & 32'hD5525488);
        ecc_check[6] = ^(d & 32'h69A46910);
    end
endfunction

function [6:0] ecc_syndrome;
    input [31:0] d;
    input [6:0]  c;
    ecc_syndrome = ecc_check(d) ^ c;
endfunction

function [31:0] ecc_correct;
    input [31:0] d;
    input [6:0]  s;
    begin
        ecc_correct = d;
        case (s)
            7'h07: ecc_correct[0] = ~d[0];
            7'h0B: ecc_correct[1] = ~d[1];
            7'h13: ecc_correct[2] = ~d[2];
            7'h23: ecc_correct[3] = ~d[3];
            7'h43: ecc_correct[4] = ~d[4];
            7'h0D: ecc_correct[5] = ~d[5];
            7'h15: ecc_correct[6] = ~d[6];
            7'h25: ecc_correct[7] = ~d[7];
            7'h45: ecc_correct[8] = ~d[8];
            7'h19: ecc_correct[9] = ~d[9];
            7'h29: ecc_correct[10] = ~d[10];
            7'h49: ecc_correct[11] = ~d[11];
            7'h31: ecc_correct[12] = ~d[12];
            7'h51: ecc_correct[13] = ~d[13];
            7'h61: ecc_correct[14] = ~d[14];
            7'h0E: ecc_correct[15] = ~d[15];
            7'h16: ecc_correct[16] = ~d[16];
            7'h26: ecc_correct[17] = ~d[17];
            7'h46: ecc_correct[18] = ~d[18];
            7'h1A: ecc_correct[19] = ~d[19];
            7'h2A: ecc_correct[20] = ~d[20];
            7'h4A: ecc_correct[21] = ~d[21];
            7'h32: ecc_correct[22] = ~d[22];
            7'h52: ecc_correct[23] = ~d[23];
            7'h62: ecc_correct[24] = ~d[24];
            7'h1C: ecc_correct[25] = ~d[25];
            7'h2C: ecc_correct[26] = ~d[26];
            7'h4C: ecc_correct[27] = ~d[27];
            7'h34: ecc_correct[28] = ~d[28];
            7'h54: ecc_correct[29] = ~d[29];
            7'h64: ecc_correct[30] = ~d[30];
            7'h38: ecc_correct[31] = ~d[31];
            default: ;
        endcase
    end
endfunction

// single error = odd-weight syndrome that is a data column or a check bit
function ecc_single;
    input [6:0] s;
    begin
        case (s)
            7'h07, 7'h0B, 7'h13, 7'h23, 7'h43, 7'h0D, 7'h15, 7'h25, 7'h45, 7'h19, 7'h29, 7'h49, 7'h31, 7'h51, 7'h61, 7'h0E, 7'h16, 7'h26, 7'h46, 7'h1A, 7'h2A, 7'h4A, 7'h32, 7'h52, 7'h62, 7'h1C, 7'h2C, 7'h4C, 7'h34, 7'h54, 7'h64, 7'h38,
            7'h01, 7'h02, 7'h04, 7'h08, 7'h10, 7'h20, 7'h40: ecc_single = 1'b1;
            default: ecc_single = 1'b0;
        endcase
    end
endfunction
