# =============================================================================
# create_vivado_project.tcl  -  ADVANCED RISC-V SoC
#
#   RV32I CPU with: hardware shadow stack, 10 low-power techniques, custom ISA
#   (mac/crc16/isqrt/min-max), SEC-DED ECC on the register file + DMEM, and a
#   RISC-V PMP memory-protection subset - on an AMBA APB bus to UART, SPI, GPIO,
#   Timer and an Interrupt Controller.  Verified entirely in Vivado simulation.
#
# In Vivado:  Tcl Console ->
#     source <this-folder>/scripts/create_vivado_project.tcl
# Then:  Flow Navigator -> Run Simulation -> Run Behavioral Simulation
#        (soc_top_tb runs the security attack demo -> RESULT : PASS)
#
# The project is created next to this repo in ./vivado_project, and every path
# is derived from the script's own location, so it works wherever the repo sits.
# =============================================================================

set root [file normalize [file dirname [info script]]/..]
set proj_dir $root/vivado_project

create_project advanced_riscv_soc $proj_dir -part xc7a35tcpg236-1 -force

# ---- design sources ----------------------------------------------------------
add_files -fileset sources_1 [glob $root/design_codes/cpu/*.v \
                                   $root/design_codes/peripherals/*.v \
                                   $root/design_codes/soc/*.v]
foreach h [glob $root/design_codes/cpu/*.vh $root/design_codes/peripherals/*.vh] {
    add_files -fileset sources_1 $h
    set_property file_type {Verilog Header} [get_files $h]
}
set_property include_dirs [list $root/design_codes/cpu $root/design_codes/peripherals] \
             [get_filesets sources_1]
set_property top soc_top [get_filesets sources_1]

# ---- simulation sources ------------------------------------------------------
add_files -fileset sim_1 [glob $root/testbench_codes/cpu/*.v \
                               $root/testbench_codes/peripherals/*.v \
                               $root/testbench_codes/soc/*.v \
                               $root/testbench_codes/app/*.v]
# header files used by the testbenches (scenario data, SEC-DED, parameters)
foreach h [glob $root/testbench_codes/peripherals/*.vh \
                $root/testbench_codes/app/*.vh \
                $root/testbench_codes/common/*.vh] {
    add_files -fileset sim_1 $h
    set_property file_type {Verilog Header} [get_files $h]
}
# program images (.mem) - Vivado copies them into the simulation run folder
add_files -fileset sim_1 [glob $root/programs/*.mem]

set_property include_dirs [list $root/design_codes/cpu \
                                $root/design_codes/peripherals \
                                $root/testbench_codes/peripherals \
                                $root/testbench_codes/app \
                                $root/testbench_codes/common] [get_filesets sim_1]
set_property top soc_top_tb [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]

# run until $finish instead of the default 1000 ns
set_property -name {xsim.simulate.runtime} -value {-all} -objects [get_filesets sim_1]

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

puts ""
puts "================================================================"
puts " Project created: $proj_dir/advanced_riscv_soc.xpr"
puts " Simulation top : soc_top_tb  (security attack demo, attack_demo.mem)"
puts ""
puts " Run   : Flow Navigator -> Run Simulation -> Run Behavioral Simulation"
puts " Apps  : set app_motor_tb or app_bms_tb as simulation top"
puts " SAPMU : sapmu_soc_tb, app_motor_sapmu_tb, app_bms_sapmu_tb,"
puts "         adaptive_power_ctrl_tb, security_strict_tb, timer_adapt_tb"
puts " Other : edit PROGRAM in testbench_codes/soc/soc_top_tb.v"
puts " Module: Simulation Sources -> right-click a *_tb -> Set as Top"
puts " Logs  : every testbench prints its full report in the Tcl Console and also"
puts "         writes it to <testbench>_console.log in the simulation folder"
puts "         ($proj_dir/advanced_riscv_soc.sim/sim_1/behav/xsim)"
puts "================================================================"
