# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Link drop: link up falls after L0. The window is centred on the drop.
# Source in the Vivado hardware manager after programming the image with its
# .ltx: source fpga/vcu118/debug/trig_link_drop.tcl

source [file join [file dirname [file normalize [info script]]] ila_common.tcl]
if {[rivet_ila_require trig_link_drop {ila_link_up ila_ltssm}]} {
  rivet_ila_arm {{ila_link_up eq1'bF}} 4096
}
