# run_vip_sim.tcl - add tb_vip.sv to the project and write the simulator scripts.
# Called by run_vip_sim.bat. Needs build/vivado/fpga_hil.xpr (vivado/create_project.tcl).
set REPO [file normalize [file join [file dirname [file normalize [info script]]] ..]]
open_project "$REPO/build/vivado/fpga_hil.xpr"
if {[llength [get_files -quiet -of_objects [get_filesets sim_1] tb_vip.sv]] == 0} {
    add_files -fileset sim_1 -norecurse "$REPO/sim/tb_vip.sv"
}
set_property top tb_vip [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
generate_target simulation [get_files design_1.bd]
update_compile_order -fileset sim_1
launch_simulation -simset sim_1 -mode behavioral -scripts_only
close_project
puts "RUN_VIP_SIM: SCRIPTS READY"
