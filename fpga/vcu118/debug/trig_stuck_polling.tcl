# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Stuck in Polling: the LTSSM has stayed in 6'h02-6'h04 for 2^24 - 1 pipe_clk
# cycles, 134 ms at the 125 MHz Gen1 PIPE clock that training runs at, far
# past Polling.Active's 24 ms. The trigger sits near the end of the window so
# the capture shows how it got there.
# Source in the Vivado hardware manager after programming the image with its
# .ltx: source fpga/vcu118/debug/trig_stuck_polling.tcl

source [file join [file dirname [file normalize [info script]]] ila_common.tcl]
if {[rivet_ila_require trig_stuck_polling {ila_poll_dwell ila_ltssm}]} {
  rivet_ila_arm {{ila_poll_dwell eq24'hFFFFFF}} 8000
}
