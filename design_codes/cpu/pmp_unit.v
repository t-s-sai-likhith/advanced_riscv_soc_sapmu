`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// PMP UNIT  -  Physical Memory Protection (RISC-V standard subset)
//
// 4 protection regions, each described by a byte of pmpcfg0 and one
// pmpaddrN register (RISC-V privileged spec, chapter "PMP"):
//
//   pmpcfg0 (0x3A0)   byte N = entry N:  [0] R  [1] W  [2] X
//                                         [4:3] A  0 OFF  1 TOR  2 NA4  3 NAPOT
//                                         [7]   L  lock
//   pmpaddrN (0x3B0+N) = address[33:2] of the region
//     TOR   : pmpaddr(N-1)*4 <= addr < pmpaddrN*4   (entry 0: from 0)
//     NA4   : the 4-byte word at pmpaddrN*4
//     NAPOT : naturally aligned power-of-two region, size 2^(k+3) bytes,
//             k = number of trailing 1s in pmpaddrN
//
// This CPU only has machine mode. As in the standard, a region only
// restricts M-mode when it is LOCKED (L = 1), and a locked entry cannot
// be changed again until reset (writes to its pmpcfg byte and pmpaddr
// are ignored; for a locked TOR entry also the pmpaddr below it).
// So firmware sets up and locks, early after reset:
//   * the code region:     X only  (no reading / overwriting of code)
//   * safety limits / keys: R only (an attacker cannot change them)
//   * peripherals:          no access from untrusted code paths
//
// The lowest-numbered matching entry decides. No match -> allowed.
// A denied access raises (standard causes, mtval = address):
//   1 instruction access fault   5 load access fault   7 store access fault
// The access never reaches memory or the bus.
//
// PROJECT-SPECIFIC EXTENSION (not part of the RISC-V PMP): DEFAULT-DENY
//   CSR 0x7C8 mpmppol  RW  [0] DENY_DATA  loads / stores that match NO entry fault
//                          [1] DENY_EXEC  fetches that match NO entry fault
//                          [7] LOCK       freezes mpmppol until reset
//   reset value 0 = standard behaviour (no match -> allowed). Only accesses
//   that match no entry at all are affected: a matching entry (locked or
//   unlocked) decides exactly as in the standard. Firmware must cover its
//   code (and data / peripherals) with entries BEFORE setting the bits,
//   otherwise the next fetch (DENY_EXEC) or access (DENY_DATA) faults.
// ============================================================

module pmp_unit #(

    parameter PMP = 1                        // 0 = no PMP (CSRs do not exist)

) (

    input  wire        clk,
    input  wire        reset,

    // CSR port
    input  wire [11:0] csr_addr,
    input  wire        csr_we,
    input  wire [31:0] csr_wdata,
    output wire        csr_hit,
    output reg  [31:0] csr_rdata,

    // checks
    input  wire [31:0] fetch_addr,           // PC
    input  wire [31:0] data_addr,            // load / store address
    output wire        x_fault,              // fetch not allowed
    output wire        r_fault,              // load not allowed at data_addr
    output wire        w_fault               // store not allowed at data_addr

);

reg [7:0]  cfg  [0:3];
reg [31:0] addr [0:3];

integer i;

// ------------------------------------------------------------
// Region match (word granularity: all accesses are aligned)
// ------------------------------------------------------------
function match;
    input [31:0] a;                          // byte address
    input integer n;
    reg   [31:0] wa, lo, x;
    begin
        wa = {2'b00, a[31:2]};               // word address = addr[33:2]
        lo = (n == 0) ? 32'b0 : addr[n-1];
        x  = addr[n] ^ (addr[n] + 32'd1);    // NAPOT: trailing ones + next bit
        case (cfg[n][4:3])
            2'd1:    match = (wa >= lo) && (wa < addr[n]);        // TOR
            2'd2:    match = (wa == addr[n]);                     // NA4
            2'd3:    match = ((wa | x) == (addr[n] | x));         // NAPOT
            default: match = 1'b0;                                // OFF
        endcase
    end
endfunction

// permission bits of the first matching LOCKED entry; {allowed, R, W, X}
function [3:0] lookup;
    input [31:0] a;
    integer n;
    reg found;
    begin
        lookup = 4'b1111;                    // no match -> allowed
        found  = 1'b0;
        for (n = 0; n < 4; n = n + 1)
            if (!found && match(a, n)) begin
                found = 1'b1;
                if (cfg[n][7])
                    lookup = {1'b0, cfg[n][0], cfg[n][1], cfg[n][2]};
            end
    end
endfunction

// any entry matches (default-deny extension)
function any_match;
    input [31:0] a;
    integer n;
    begin
        any_match = 1'b0;
        for (n = 0; n < 4; n = n + 1)
            if (match(a, n))
                any_match = 1'b1;
    end
endfunction

reg        pol_dd, pol_dx, pol_lock;     // mpmppol (default-deny policy)

wire [3:0] f_perm = lookup(fetch_addr);
wire [3:0] d_perm = lookup(data_addr);

wire f_nomatch = pol_dx && !any_match(fetch_addr);
wire d_nomatch = pol_dd && !any_match(data_addr);

assign x_fault = PMP && ((!f_perm[3] && !f_perm[0]) || f_nomatch);
assign r_fault = PMP && ((!d_perm[3] && !d_perm[2]) || d_nomatch);
assign w_fault = PMP && ((!d_perm[3] && !d_perm[1]) || d_nomatch);

// ------------------------------------------------------------
// CSRs
// ------------------------------------------------------------
wire is_cfg  = (csr_addr == `CSR_PMPCFG0);
wire is_addr = (csr_addr[11:2] == `CSR_PMPADDR0 >> 2);   // 0x3B0 .. 0x3B3
wire is_pol  = (csr_addr == `CSR_MPMPPOL);
wire [1:0] an = csr_addr[1:0];

assign csr_hit = PMP && (is_cfg || is_addr || is_pol);

always @(*) begin
    if (is_cfg)
        csr_rdata = {cfg[3], cfg[2], cfg[1], cfg[0]};
    else if (is_pol)
        csr_rdata = {24'b0, pol_lock, 5'b0, pol_dx, pol_dd};
    else
        csr_rdata = addr[an];
end

always @(posedge clk) begin
    if (reset || !PMP) begin
        pol_dd   <= 1'b0;
        pol_dx   <= 1'b0;
        pol_lock <= 1'b0;
    end
    else if (csr_we && is_pol && !pol_lock) begin
        pol_dd   <= csr_wdata[0];
        pol_dx   <= csr_wdata[1];
        pol_lock <= csr_wdata[7];
    end
end

// a pmpaddr is frozen if its entry is locked, or if the entry above is a
// locked TOR entry (which uses it as its lower bound)
function addr_locked;
    input integer n;
    begin
        addr_locked = cfg[n][7] ||
                      ((n < 3) && cfg[n+1][7] && cfg[n+1][4:3] == 2'd1);
    end
endfunction

// pmpcfg byte as stored: bits 6:5 read as 0; W without R is reserved -> W cleared
function [7:0] cfg_warl;
    input [7:0] v;
    cfg_warl = {v[7], 2'b00, v[4:3], v[2], v[1] & v[0], v[0]};
endfunction

always @(posedge clk) begin
    if (reset || !PMP) begin
        for (i = 0; i < 4; i = i + 1) begin
            cfg[i]  <= 8'b0;
            addr[i] <= 32'b0;
        end
    end
    else if (csr_we) begin
        if (is_cfg) begin
            for (i = 0; i < 4; i = i + 1)
                if (!cfg[i][7])
                    cfg[i] <= cfg_warl(csr_wdata[8*i +: 8]);
        end
        else if (is_addr && !addr_locked(an))
            addr[an] <= csr_wdata;
    end
end

endmodule
