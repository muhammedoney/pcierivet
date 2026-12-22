# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Make an implementation run route with setup margin to spare. Call it after
# the run's strategy is set.
set rivet_route_margin_dir [file normalize [file dirname [info script]]]
proc rivet_route_margin {run} {
  global rivet_route_margin_dir
  foreach {step file} {PRE route_margin_pre.tcl POST route_margin_post.tcl} {
    set_property STEPS.ROUTE_DESIGN.TCL.$step \
      [file join $rivet_route_margin_dir $file] $run
  }
}

# WNS, TNS, WHS, and THS of the open routed design. The STATS.* properties of
# a run that stops at route_design still include the extra uncertainty.
proc rivet_design_timing {} {
  set_clock_uncertainty -setup 0 [get_clocks]
  set res [list]
  foreach kind {setup hold} {
    set worst [get_property SLACK [lindex [get_timing_paths -$kind -max_paths 1] 0]]
    set total 0.0
    foreach p [get_timing_paths -quiet -$kind -nworst 1 -max_paths 100000 -slack_lesser_than 0] {
      set total [expr {$total + [get_property SLACK $p]}]
    }
    lappend res $worst $total
  }
  return $res
}
