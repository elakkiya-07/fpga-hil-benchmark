# create_project.tcl - make the Vivado project from the source files in this repo.
#
# Run from the repo folder:
#   vivado -mode batch -source vivado/create_project.tcl
#
# Result: build/vivado/fpga_hil.xpr   (the build folder is not stored in git)
# All paths are worked out from where this file is, so the repo can be in any folder.

set REPO [file normalize [file join [file dirname [file normalize [info script]]] ..]]
set PROJ_DIR "$REPO/build/vivado"

if {[file exists "$PROJ_DIR/fpga_hil.xpr"]} {
    error "STOP: $PROJ_DIR/fpga_hil.xpr already exists. Delete build/vivado to start again."
}

# The chip on the PYNQ-Z2. All board settings (DDR, clocks, pins) are inside design_1_bd.tcl,
# so the PYNQ-Z2 board files do not have to be installed.
create_project fpga_hil $PROJ_DIR -part xc7z020clg400-1

# 1. the test block
add_files -norecurse "$REPO/rtl/adder_axis.v"
update_compile_order -fileset sources_1

# 2. the block design: Zynq PS + AXI DMA + test block
source "$REPO/vivado/design_1_bd.tcl"
open_bd_design [get_files design_1.bd]     ;# the exported script closes it when it finishes
validate_bd_design
save_bd_design

# 3. the top-level wrapper around the block design
set BD [get_files design_1.bd]
set WRAPPER [make_wrapper -files $BD -top]
add_files -norecurse $WRAPPER
set_property top design_1_wrapper [current_fileset]
update_compile_order -fileset sources_1

puts "CREATE_PROJECT: DONE - $PROJ_DIR/fpga_hil.xpr"
close_project
