# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Checks, without hardware, that every probe the trigger scripts use is in an
# .ltx file. Default: the implemented Gen2 image's .ltx.
#   vivado -mode batch -source fpga/vcu118/debug/check_ltx.tcl [-tclargs <file.ltx>]

set here [file dirname [file normalize [info script]]]
if {[info exists argv] && [llength $argv] == 1} {
  set ::rivet_ltx [lindex $argv 0]
}
set ::rivet_ila_check_only 1
foreach t {trig_stuck_polling trig_stuck_config trig_recovery_loop trig_link_drop} {
  if {[catch {source [file join $here $t.tcl]} err]} {
    puts "FAIL: $err"
    exit 1
  }
}
puts "PASS: every trigger probe is in the .ltx"
