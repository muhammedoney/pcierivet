# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Stuck in Configuration: the LTSSM has stayed in 6'h05-6'h0A for 2^24 - 1
# pipe_clk cycles (134 ms at Gen1), past every Configuration timeout. The
# trigger sits near the end of the window.
# Source in the Vivado hardware manager after programming the image with its
# .ltx: source fpga/vcu118/debug/trig_stuck_config.tcl

source [file join [file dirname [file normalize [info script]]] ila_common.tcl]
if {[rivet_ila_require trig_stuck_config {ila_cfg_dwell ila_ltssm}]} {
  rivet_ila_arm {{ila_cfg_dwell eq24'hFFFFFF}} 8000
}
