# =============================================================================
# synth.tcl - Vivado batch synthesis of the complete SoC (no board needed)
#
#   vivado -mode batch -source scripts/synth.tcl -tclargs <build_dir>
#
# Out-of-context mode: synthesized as a block, so the port count does not
# have to fit the package pins.
# =============================================================================

set root  [file normalize [file dirname [info script]]/..]
set build [expr {[llength $argv] > 0 ? [lindex $argv 0] : "$root/build"}]
set part  xc7a35tcpg236-1           ;# Artix-7 (same device as Basys-3)

file mkdir $build

read_verilog [glob $root/design_codes/cpu/*.v $root/design_codes/peripherals/*.v $root/design_codes/soc/*.v]
set_property include_dirs [list $root/design_codes/cpu $root/design_codes/peripherals] [current_fileset]

synth_design -top soc_top -part $part -mode out_of_context \
             -generic IMEM_FILE=$root/programs/attack_demo.mem

create_clock -name clk -period 20.000 [get_ports clk]     ;# 50 MHz target

report_utilization    -file $build/synth_utilization.rpt
report_timing_summary -file $build/synth_timing.rpt
report_utilization
report_timing_summary -max_paths 1
