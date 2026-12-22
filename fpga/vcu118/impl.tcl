# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Implement an existing VCU118 project and write the bitstream.
# Does not create the project.
#
#   fpga\vcu118\impl.cmd
#
#   vivado -mode batch -source fpga/vcu118/impl.tcl

set script_dir [file normalize [file dirname [info script]]]
set gen4 0
if {[info exists argv] && [llength $argv] == 2 &&
    [lindex $argv 0] eq "4" && [lindex $argv 1] eq "ep"} {
  set gen4 1
} elseif {[info exists argv] && [llength $argv] != 0} {
  error "usage: no arguments, or: 4 ep"
}
set build_dir [file join $script_dir build [expr {$gen4 ? "gen4_ep" : ""}]]
set xpr [file join $build_dir rivet_vcu118.xpr]

if {![file exists $xpr]} {
  puts "ERROR: Missing $xpr. Run create_project.cmd first."
  exit 1
}

open_project $xpr

set syn  [get_runs synth_1]
set impl [get_runs impl_1]

if {$gen4} {
  set syn_strat "Vivado Synthesis Defaults"
  set impl_strat Performance_ExplorePostRoutePhysOpt
} else {
  set syn_strat Flow_PerfOptimized_high
  set impl_strat Performance_ExplorePostRoutePhysOpt
}
if {[catch {set_property strategy $syn_strat $syn} err]} {
  puts "WARN: synth strategy not applied: $err"
}
# A previous run stored -global_retiming here. synth_design rejects that flag.
catch {
  set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {} -objects $syn
}

if {[catch {set_property strategy $impl_strat $impl} err]} {
  puts "WARN: $err"
  puts "WARN: falling back to Performance_Explore"
  set_property strategy Performance_Explore $impl
}
if {!$gen4} {
  source [file join $script_dir route_margin.tcl]
  rivet_route_margin $impl
}

reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
if {[catch {wait_on_run impl_1} err]} {
  puts "WARN: wait_on_run: $err"
}

set st   [get_property STATUS   $impl]
set prog [get_property PROGRESS $impl]
puts "impl_1 status=$st progress=$prog"
if {$prog ne "100%"} {
  puts "ERROR: impl_1 failed ($st). See [file join $script_dir build]"
  catch {close_project}
  exit 1
}

set wns [get_property STATS.WNS $impl]
set tns [get_property STATS.TNS $impl]
set whs [get_property STATS.WHS $impl]
puts "WNS=$wns ns  TNS=$tns ns  WHS=$whs ns"
if {$wns < 0.0 || $whs < 0.0} {
  puts "ERROR: timing not met: WNS=$wns TNS=$tns WHS=$whs"
  catch {close_project}
  exit 1
}

# The link ILA (Gen2 image): its probes file and the debug core report.
if {!$gen4} {
  set ltx [file join $build_dir rivet_vcu118.runs impl_1 rivet_vcu118_ep.ltx]
  if {![file exists $ltx]} {
    puts "ERROR: no ILA probes file $ltx"
    catch {close_project}
    exit 1
  }
  open_run impl_1
  set dbg_rpt [file join $build_dir debug_core.rpt]
  report_debug_core -file $dbg_rpt
  puts "ILA probes: $ltx"
  puts "Debug cores: $dbg_rpt"
}
puts "PASS: bitstream timing closed"
if {$gen4} {
  set bits [glob -nocomplain -directory [file join $build_dir rivet_vcu118.runs impl_1] *.bit]
  if {[llength $bits] == 0} {
    puts "ERROR: no bitstream under impl_1"
    catch {close_project}
    exit 1
  }
  set dst [file join $build_dir rivet_vcu118_gen4_ep.bit]
  file copy -force [lindex $bits 0] $dst
  puts "Bitstream: $dst"
}
puts "Project: $xpr"
close_project
exit 0
