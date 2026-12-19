#!/usr/bin/env bash
# run_sim.sh - simulate the test block alone with Vivado's simulator (no board, no project).
#   Run from anywhere:  bash sim/run_sim.sh      Expected: ALL TESTS PASSED
# The Vivado tools must be on the PATH:  source <your folder>/2025.2/Vivado/settings64.sh
set -eo pipefail
command -v xvlog >/dev/null || { echo "STOP: xvlog not found. Source Vivado's settings64.sh first."; exit 1; }
REPO=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$REPO/build/sim"
cd "$REPO/build/sim"
xvlog "$REPO/rtl/adder_axis.v" "$REPO/sim/tb_adder_axis.v"
xelab tb_adder_axis -s tb_sim
xsim tb_sim -R | tee run.log
grep -q "ALL TESTS PASSED" run.log || { echo "SIMULATION FAILED"; exit 1; }
