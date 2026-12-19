# load_board.tcl - put the bitstream into the PL and run h2d_board.elf on ARM core 0,
#                  over the micro-USB (JTAG) cable. Nothing is written to the SD card or flash:
#                  after a power-off the board forgets it, just run this again.
#
# Run with:   scripts\load_board.bat           (board connected, boot jumper on JTAG)
#             scripts\load_board.bat check     (only checks that all files exist; no board needed)
#
# Order matters (same order Vitis itself uses for Zynq-7000):
#   1. reset the whole chip            -> clean start
#   2. load the bitstream into the PL  -> DMA + test block exist
#   3. ps7_init                        -> DDR, clocks, MIO pins (Ethernet, UART) set up
#   4. ps7_post_config                 -> opens the PS<->PL level shifters (must be AFTER step 2)
#   5. download the .elf, start it     -> program prints on the UART (115200 baud)
#
# The bitstream, the XSA and ps7_init.tcl all come from the same platform, so the PL clock
# always matches the design that was built.

set REPO [file normalize [file join [file dirname [file normalize [info script]]] ..]]
set HW   "$REPO/build/vitis_ws/hil_platform/export/hil_platform/hw"
set BIT  "$HW/sdt/design_1_wrapper.bit"
set INIT "$HW/sdt/ps7_init.tcl"
set XSA  "$HW/design_1_wrapper.xsa"
set ELF  "$REPO/build/vitis_ws/h2d_board/build/h2d_board.elf"

foreach f [list $BIT $INIT $XSA $ELF] {
    if {![file exists $f]} { error "STOP: missing file $f" }
    puts "OK  file found: $f"
}
if {[lindex $argv 0] eq "check"} {
    puts "LOAD_BOARD: CHECK ONLY - all files present, board not touched"
    exit 0
}

puts "STEP 1: connecting to the board over JTAG"
connect
targets -set -nocase -filter {name =~ "APU*"}
rst -system
after 3000

puts "STEP 2: loading the bitstream into the PL"
targets -set -nocase -filter {name =~ "xc7z020*"}
fpga -file $BIT

puts "STEP 3: PS setup (DDR, clocks, pins)"
targets -set -nocase -filter {name =~ "APU*"}
loadhw -hw $XSA -mem-ranges [list {0x40000000 0xbfffffff}] -regs
configparams force-mem-access 1
source $INIT
ps7_init
puts "STEP 4: opening PS<->PL connections"
ps7_post_config

puts "STEP 5: downloading and starting h2d_board.elf on ARM core 0"
targets -set -nocase -filter {name =~ "*A9*#0"}
dow $ELF
configparams force-mem-access 0
con
puts "LOAD_BOARD: DONE - the program is running. Watch the UART terminal (115200 baud)."
exit 0
