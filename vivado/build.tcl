# build.tcl - synthesis, place and route, bitstream, timing check, hardware file (XSA).
#
# Run from the repo folder, after create_project.tcl:
#   vivado -mode batch -source vivado/build.tcl
#
# Result: build/design_1_wrapper.xsa   (has the bitstream and the PS setup inside)
#         build/timing.rpt, build/utilization.rpt
# If timing is not met, the script stops and no XSA is written.

set REPO [file normalize [file join [file dirname [file normalize [info script]]] ..]]
set XSA  "$REPO/build/design_1_wrapper.xsa"

# Remove the old hardware file first, so a failed build can never leave a stale one behind.
file delete -force $XSA

open_project "$REPO/build/vivado/fpga_hil.xpr"

# Pick up edits made to the test block since the last build.
open_bd_design [get_files design_1.bd]
update_module_reference [get_ips -quiet *adder_axis*]
validate_bd_design
save_bd_design
generate_target all [get_files design_1.bd]
foreach r [get_runs] { reset_run $r }

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set status [get_property STATUS [get_runs impl_1]]
puts "BUILD: impl_1 status = $status"
if {![string match "*write_bitstream Complete*" $status]} { error "STOP: bitstream not made ($status)" }

open_run impl_1
report_timing_summary -file "$REPO/build/timing.rpt"
report_utilization    -file "$REPO/build/utilization.rpt"
set wns [get_property SLACK [get_timing_paths -setup -max_paths 1 -nworst 1]]
set whs [get_property SLACK [get_timing_paths -hold  -max_paths 1 -nworst 1]]
puts "BUILD: WNS (setup) = $wns ns   WHS (hold) = $whs ns"
if {$wns < 0 || $whs < 0} { error "STOP: timing NOT met - no XSA written" }

write_hw_platform -fixed -include_bit -file $XSA
puts "BUILD: DONE - $XSA"
close_project
