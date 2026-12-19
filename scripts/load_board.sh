#!/usr/bin/env bash
# load_board.sh - runs load_board.tcl with AMD's xsdb (local JTAG only).
#   bash scripts/load_board.sh         -> load bitstream + run h2d_board.elf (board connected)
#   bash scripts/load_board.sh check   -> only check that all files exist
# xsdb must be on the PATH:  source <your folder>/2025.2/Vivado/settings64.sh
command -v xsdb >/dev/null || { echo "STOP: xsdb not found. Source Vivado's settings64.sh first."; exit 1; }
exec xsdb "$(cd "$(dirname "$0")" && pwd)/load_board.tcl" "$@"
