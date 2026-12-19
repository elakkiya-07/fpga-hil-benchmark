#!/usr/bin/env bash
# run_vip_sim.sh - simulate the COMPLETE block design (Zynq model + DMA + test block).
#   First run vivado/create_project.tcl. Expected at the end: OVERALL : PASS
# The Vivado tools must be on the PATH:  source <your folder>/2025.2/Vivado/settings64.sh
set -eo pipefail
command -v vivado >/dev/null || { echo "STOP: vivado not found. Source Vivado's settings64.sh first."; exit 1; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
[ -f "$REPO/build/vivado/fpga_hil.xpr" ] || { echo "STOP: run vivado/create_project.tcl first"; exit 1; }
cd "$REPO/build"
vivado -mode batch -source "$REPO/sim/run_vip_sim.tcl"
cd "$REPO/build/vivado/fpga_hil.sim/sim_1/behav/xsim"
rm -f simulate.log          # so an old PASS can never be read by mistake
bash compile.sh
bash elaborate.sh
bash simulate.sh
grep -q "OVERALL *: PASS" simulate.log || { echo "SIMULATION FAILED"; exit 1; }
