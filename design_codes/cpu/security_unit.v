`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// SECURITY UNIT  -  Hardware Shadow Stack (Return-Address Protection)
//
// THE ATTACK IT STOPS
//   A function saves its return address (ra) on the normal stack in
//   data memory. A buffer overflow can overwrite that saved value, so
//   the final "ret" jumps to attacker-chosen code (return-oriented
//   programming / stack smashing).
//
// HOW IT WORKS
//   The CPU keeps a SECOND copy of every return address in this small
//   on-chip memory, which software cannot address with loads/stores:
//
//     CALL   (JAL/JALR with rd = x1/ra or x5/t0)    -> push PC+4
//     RETURN (JALR with rs1 = x1/x5, rd not x1/x5)  -> pop and compare
//
//   (This is the call/return convention defined in the RISC-V spec
//    for return-address prediction, so normal compiled code works
//    unchanged.)
//
//   If the return target differs from the saved copy -> VIOLATION:
//     trap_on_fault = 1 : the return is NOT executed, the CPU takes an
//                         exception with mcause = 24 (custom cause),
//                         mtval = attempted target address
//     trap_on_fault = 0 : "monitor mode" - only counted
//
// OVERFLOW
//   DEPTH entries in a circular buffer. Deeper call chains overwrite the
//   oldest entry (counted in "lost"); those returns cannot be checked
//   and are let through - recursion never causes a false alarm.
//
// STRICT OVERFLOW MODE (msecctl[3] = 1, off at reset)
//   The compatibility behaviour above lets returns whose saved copy was
//   overwritten pass unchecked. In strict mode nothing is ever overwritten:
//     * a CALL that finds the shadow stack FULL is a violation (cause 24,
//       mtval = call target, mepc = the call). In trap mode the call does
//       not execute: no rd write, no push, so the trap is precise and the
//       handler can e.g. switch to compatibility mode and retry with MRET.
//       In monitor mode the call executes (the oldest entry is overwritten,
//       as in compatibility mode) and the violation is only counted.
//     * a RETURN with an empty shadow stack is always a violation (also if
//       entries were lost earlier in compatibility mode).
//   msecstat[9] = a strict overflow happened (sticky, cleared by clear),
//   msecstat[10] = the LAST violation was a strict overflow (1) or a bad
//   return (0). msecexp / msecgot of an overflow = the return address that
//   could not be saved / the call target.
//
// COST: no extra clock cycles - the check runs in parallel with the
//   JALR in the same single cycle.
//
// CSRs (machine mode)
//   0x7C0 msecctl    RW  [0] enable  [1] trap_on_fault  [2] clear (write 1)
//                        [3] strict overflow mode
//                        reset value = 0x3 : protection ON, trap ON, compatible
//   0xFC0 msecstat   RO  [7:0] depth  [8] overflowed  [9] strict overflow
//                        [10] last violation was an overflow  [31:16] lost
//   0xFC1 msecfaults RO  number of violations detected
//   0xFC2 msecexp    RO  expected (saved) return address, last violation
//   0xFC3 msecgot    RO  attempted return address,        last violation
// ============================================================

module security_unit #(

    parameter DEPTH = 16                     // power of 2

) (

    input  wire        clk,
    input  wire        reset,

    // ---------------- current instruction ----------------
    input  wire        is_call,
    input  wire        is_ret,
    input  wire [31:0] call_link,            // PC + 4 of the call
    input  wire [31:0] ret_target,           // where the return wants to go

    // ---------------- commit ----------------
    input  wire        instr_retired,        // instruction completed normally
    input  wire        sec_trap_taken,       // this return raised a security trap

    // ---------------- to the trap logic ----------------
    output wire        fault_trap,           // raise exception cause 24 now
    output wire        fault_detect,         // violation seen (also in monitor mode)

    // ---------------- CSR port ----------------
    input  wire [11:0] csr_addr,
    input  wire        csr_we,
    input  wire [31:0] csr_wdata,
    output wire        csr_hit,
    output reg  [31:0] csr_rdata

);

localparam AW = $clog2(DEPTH);

// ------------------------------------------------------------
// Storage (not memory-mapped: software cannot overwrite it)
// ------------------------------------------------------------

reg [31:0] stack [0:DEPTH-1];
reg [AW-1:0] ptr;                 // next free slot
reg [AW:0]   count;               // valid entries (0..DEPTH)
reg [15:0]   lost;                // entries overwritten by overflow
reg          overflowed;

reg          enable;
reg          trap_mode;
reg          strict;
reg          ovf_seen;                    // a strict overflow happened
reg          last_ovf;                    // last violation was an overflow
reg [31:0]   faults;
reg [31:0]   last_expected;
reg [31:0]   last_attempted;

wire         empty   = (count == 0);
wire         full    = (count == DEPTH);
wire [31:0]  top     = stack[ptr - 1'b1];

// ------------------------------------------------------------
// Check (combinational, same cycle as the return)
//   - return with an entry      : target must equal the saved copy
//   - return with nothing saved : violation, unless entries were lost
//                                 to overflow (then it can't be checked)
//                                 - strict mode: always a violation
//   - strict mode, call with a full shadow stack: violation
// ------------------------------------------------------------

wire bad = is_ret && ( empty ? (strict || lost == 0) : (ret_target != top) );
wire ovf = is_call && full && strict;

assign fault_detect = enable && (bad || ovf);
assign fault_trap   = fault_detect && trap_mode;

wire commit = instr_retired || sec_trap_taken;

// ------------------------------------------------------------
// Update
// ------------------------------------------------------------

// Stack memory write: separate block without reset so synthesis can
// map it to distributed RAM (LUT-RAM) instead of flip-flops.
// A call is only pushed when it really executes (a call that raised the
// strict-overflow trap does not change the shadow stack).
wire do_push = enable && instr_retired && is_call;

always @(posedge clk)
    if (!reset && do_push)
        stack[ptr] <= call_link;

always @(posedge clk) begin

    if (reset) begin
        ptr            <= 0;
        count          <= 0;
        lost           <= 0;
        overflowed     <= 1'b0;
        enable         <= 1'b1;        // secure by default
        trap_mode      <= 1'b1;
        strict         <= 1'b0;        // compatible overflow policy
        ovf_seen       <= 1'b0;
        last_ovf       <= 1'b0;
        faults         <= 32'b0;
        last_expected  <= 32'b0;
        last_attempted <= 32'b0;
    end

    else begin

        if (enable && commit) begin

            if (is_call) begin                          // ---- push (only if executed)
                if (instr_retired) begin
                ptr        <= ptr + 1'b1;
                if (count == DEPTH) begin               // oldest overwritten
                    overflowed <= 1'b1;
                    lost       <= lost + 1'b1;
                end
                else
                    count <= count + 1'b1;
                end
            end

            else if (is_ret) begin                      // ---- pop
                if (!empty) begin
                    ptr   <= ptr - 1'b1;
                    count <= count - 1'b1;
                end
                else if (lost != 0)
                    lost <= lost - 1'b1;
            end

            if (fault_detect) begin                     // ---- log violation
                faults         <= faults + 1'b1;
                last_ovf       <= ovf;
                if (ovf) begin                          // strict overflow
                    ovf_seen       <= 1'b1;
                    last_expected  <= call_link;        // could not be saved
                    last_attempted <= ret_target;       // call target
                end
                else begin
                    last_expected  <= empty ? 32'b0 : top;
                    last_attempted <= ret_target;
                end
            end

        end

        // CSR write (wins over the updates above)
        if (csr_we && csr_addr == `CSR_MSECCTL) begin       // (write data from csr_unit)
            enable    <= csr_wdata[0];
            trap_mode <= csr_wdata[1];
            strict    <= csr_wdata[3];
            if (csr_wdata[2]) begin                     // clear
                ptr        <= 0;
                count      <= 0;
                lost       <= 0;
                overflowed <= 1'b0;
                ovf_seen   <= 1'b0;
                last_ovf   <= 1'b0;
                faults     <= 32'b0;
            end
        end

    end

end

// ------------------------------------------------------------
// CSR read
// ------------------------------------------------------------

assign csr_hit = (csr_addr == `CSR_MSECCTL)    || (csr_addr == `CSR_MSECSTAT) ||
                 (csr_addr == `CSR_MSECFAULTS) || (csr_addr == `CSR_MSECEXP)  ||
                 (csr_addr == `CSR_MSECGOT);

always @(*) begin

    case (csr_addr)
        `CSR_MSECCTL:    csr_rdata = {28'b0, strict, 1'b0, trap_mode, enable};
        `CSR_MSECSTAT:   csr_rdata = {lost, 5'b0, last_ovf, ovf_seen, overflowed, {(7-AW){1'b0}}, count};
        `CSR_MSECFAULTS: csr_rdata = faults;
        `CSR_MSECEXP:    csr_rdata = last_expected;
        `CSR_MSECGOT:    csr_rdata = last_attempted;
        default:         csr_rdata = 32'b0;
    endcase

end

endmodule
