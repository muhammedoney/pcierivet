# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Implement the existing Gen2 project with several strategies from the same
# synthesis and record the timing of each, to show how much margin the design
# has beyond one lucky run. Results: build/impl_sweep.csv (repository root),
# one row per strategy, written as each run finishes. A run below the margin
# also gets build/impl_sweep_<n>_timing.rpt (report_timing_summary, 20 paths).
# The first completed run is also reviewed: build/impl_sweep_cdc.rpt (critical
# CDC items) and build/impl_sweep_methodology.rpt. Waivers, each with its
# reason, are in constraints/vcu118_waivers.xdc; an unwaived critical item
# fails the script.
#
#   vivado -mode batch -source fpga/vcu118/sweep_impl.tcl
#   vivado -mode batch -source fpga/vcu118/sweep_impl.tcl -tclargs Performance_Explore
#   vivado -mode batch -source fpga/vcu118/sweep_impl.tcl -tclargs -reroute
#
# Run create_project.cmd first. Runs are named impl_sweep_<n> and replace any
# earlier ones of that name; impl_1 (the bitstream run) is left alone.
# Each run routes with margin to spare (route_margin.tcl); its timing is then
# measured on the routed design with the real clock constraints. -reroute keeps
# the placement of the existing runs and only repeats routing; use it when
# neither the RTL nor anything before route_design has changed.

set script_dir [file normalize [file dirname [info script]]]
set repo_root  [file normalize [file join $script_dir .. ..]]
set xpr        [file join $script_dir build rivet_vcu118.xpr]
set out_dir    [file join $repo_root build]
set csv        [file join $out_dir impl_sweep.csv]

set wns_min 0.100
set whs_min 0.000
set strategies {
  {Vivado Implementation Defaults}
  Performance_Explore
  Performance_ExtraTimingOpt
  Performance_NetDelay_high
  Congestion_SpreadLogic_high
}
set reroute 0
if {[info exists argv] && [lindex $argv 0] eq "-reroute"} {
  set reroute 1
  set argv [lrange $argv 1 end]
}
if {[info exists argv] && [llength $argv] > 0} {
  set strategies $argv
}
source [file join $script_dir route_margin.tcl]

if {![file exists $xpr]} {
  puts "ERROR: missing $xpr. Run create_project.cmd first."
  exit 1
}
file mkdir $out_dir
open_project $xpr

# Projects created before the waiver file existed.
set waivers [file join $script_dir constraints vcu118_waivers.xdc]
if {[llength [get_files -quiet -of_objects [get_filesets constrs_1] $waivers]] == 0} {
  add_files -fileset constrs_1 -norecurse $waivers
}

set syn [get_runs synth_1]
if {[get_property PROGRESS $syn] ne "100%" || [get_property NEEDS_REFRESH $syn]} {
  reset_run synth_1
  launch_runs synth_1 -jobs 8
  wait_on_run synth_1
  if {[get_property PROGRESS $syn] ne "100%"} {
    puts "ERROR: synth_1 failed"
    exit 1
  }
}
set flow [get_property FLOW [get_runs impl_1]]

set fh [open $csv w]
puts $fh "strategy,status,wns_ns,tns_ns,whs_ns,ths_ns,meets_margin"
close $fh

set all_ok 1
set n 0
set reviewed ""
foreach s $strategies {
  incr n
  set run impl_sweep_$n
  if {$reroute} {
    set r [get_runs -quiet $run]
    if {[llength $r] == 0 || [get_property STRATEGY $r] ne $s || [get_property NEEDS_REFRESH $r]} {
      puts "ERROR: -reroute needs an up-to-date $run placed with $s"
      exit 1
    }
    reset_run $run -from_step route_design
  } else {
    if {[llength [get_runs -quiet $run]] > 0} {
      delete_runs $run
    }
    create_run $run -parent_run synth_1 -flow $flow -strategy $s
  }
  rivet_route_margin [get_runs $run]
  launch_runs $run -to_step route_design -jobs 8
  catch {wait_on_run $run}
  set r [get_runs $run]
  set status [get_property STATUS $r]
  if {[get_property PROGRESS $r] ne "100%"} {
    set wns NA; set tns NA; set whs NA; set ths NA; set ok 0
  } else {
    open_run $run -name sweep_$n
    lassign [rivet_design_timing] wns tns whs ths
    puts "SWEEP $n: recorded with the routing margin: WNS=[get_property STATS.WNS $r] WHS=[get_property STATS.WHS $r]"
    set ok [expr {$wns >= $wns_min && $whs >= $whs_min}]
  }
  if {$reviewed eq "" && $wns ne "NA"} {
    set reviewed $run
  }
  if {!$ok} {
    set all_ok 0
    if {$wns ne "NA"} {
      report_timing_summary -max_paths 20 -file [file join $out_dir impl_sweep_${n}_timing.rpt]
    }
  }
  if {$wns ne "NA"} { close_design }
  set fh [open $csv a]
  puts $fh "\"$s\",\"$status\",$wns,$tns,$whs,$ths,[expr {$ok ? "yes" : "no"}]"
  close $fh
  puts "SWEEP $n: $s: WNS=$wns TNS=$tns WHS=$whs THS=$ths [expr {$ok ? "meets" : "BELOW"} ] margin"
}

# CDC and methodology review of one routed run.
set health_ok 0
if {$reviewed ne ""} {
  open_run $reviewed -name review
  set cdc_rpt  [file join $out_dir impl_sweep_cdc.rpt]
  set meth_rpt [file join $out_dir impl_sweep_methodology.rpt]
  report_cdc -severity {Critical} -details -file $cdc_rpt
  report_methodology -file $meth_rpt
  set crit_cdc 0
  set fh [open $cdc_rpt r]
  foreach line [split [read $fh] "\n"] {
    if {[regexp {^(CDC-[0-9]+)\s+Critical\s+([0-9]+)} $line -> id cnt]} {
      incr crit_cdc $cnt
      puts "UNWAIVED: $id x$cnt ($cdc_rpt)"
    }
  }
  close $fh
  set crit_meth 0
  set fh [open $meth_rpt r]
  foreach line [split [read $fh] "\n"] {
    if {[regexp {^\|\s*(\S+)\s*\|\s*Critical Warning\s*\|.*\|\s*([0-9]+)\s*\|\s*$} $line -> id cnt]} {
      incr crit_meth $cnt
      puts "UNWAIVED: $id x$cnt ($meth_rpt)"
    }
  }
  close $fh
  close_design
  puts "REVIEW ($reviewed): critical CDC $crit_cdc, critical methodology $crit_meth (unwaived)"
  set health_ok [expr {$crit_cdc == 0 && $crit_meth == 0}]
}

close_project
puts "Results: $csv"
if {!$health_ok} {
  puts "FAIL: unwaived critical CDC or methodology items (see build/impl_sweep_cdc.rpt, build/impl_sweep_methodology.rpt)"
}
if {!$all_ok} {
  puts "FAIL: at least one strategy is below WNS $wns_min ns or WHS $whs_min ns (see build/impl_sweep_<n>_timing.rpt)"
}
if {$all_ok && $health_ok} {
  puts "PASS: every strategy meets WNS >= $wns_min ns and WHS >= $whs_min ns; no unwaived critical CDC or methodology items"
  exit 0
}
exit 1
