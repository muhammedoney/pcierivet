# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Recovery loop: bit 4 of CNT_RECOVERY rises, i.e. the 16th Recovery entry
# since CPU_RESET or CLEAR (then every 32nd). Watch ila_ltssm and RxStatus
# around it.
# Source in the Vivado hardware manager after programming the image with its
# .ltx: source fpga/vcu118/debug/trig_recovery_loop.tcl

source [file join [file dirname [file normalize [info script]]] ila_common.tcl]
if {[rivet_ila_require trig_recovery_loop {ila_recov_cnt4 ila_ltssm ila_rxstatus}]} {
  rivet_ila_arm {{ila_recov_cnt4 eq1'bR}} 4096
}
