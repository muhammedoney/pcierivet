# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Implement the VCU118 BFM-parameter project and write a post-impl functional
# netlist of the fabric. Encrypted PG239 (pcie_phy_0 / GTY) is stripped so
# Questa compiles the behavioral IP model instead of GT SIMPRIM.
#
#   vivado -mode batch -source fpga/vcu118/export_funcsim.tcl
#   fpga\vcu118\export_funcsim.cmd
#
# Create first:
#   vivado -mode batch -source fpga/vcu118/create_project.tcl -tclargs bfm_funcsim
#
# Output (gitignored): fpga/vcu118/build/bfm_funcsim/sim/rivet_vcu118_ep_bfm_funcsim.v

set script_dir [file normalize [file dirname [info script]]]
set build_dir  [file join $script_dir build bfm_funcsim]
set xpr        [file join $build_dir rivet_vcu118.xpr]
set sim_dir    [file join $build_dir sim]
set netlist    [file join $sim_dir rivet_vcu118_ep_bfm_funcsim.v]
set netlist_raw [file join $sim_dir rivet_vcu118_ep_bfm_funcsim.raw.v]

if {![file exists $xpr]} {
  puts "ERROR: Missing $xpr"
  puts "Run: vivado -mode batch -source fpga/vcu118/create_project.tcl -tclargs bfm_funcsim"
  exit 1
}

# Drop pcie_phy_0* modules from the funcsim dump. GTY behavioral models come
# from the PG239 example sim files in the Questa compile.
proc rivet_strip_phy_modules {infile outfile} {
  set fh [open $infile r]
  set text [read $fh]
  close $fh
  set out [open $outfile w]
  set skip 0
  foreach line [split $text "\n"] {
    if {!$skip && [regexp {^\s*module\s+(pcie_phy_0\w*)} $line -> name]} {
      set skip 1
      puts $out "// stripped $name — compile PG239 pcie_phy_0 sim instead"
      continue
    }
    if {$skip} {
      if {[regexp {^\s*endmodule\M} $line]} {
        set skip 0
      }
      continue
    }
    puts $out $line
  }
  close $out
}

open_project $xpr

set syn  [get_runs synth_1]
set impl [get_runs impl_1]

catch {
  set_property strategy Flow_PerfOptimized_high $syn
}
catch {
  set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {} -objects $syn
}
if {[catch {set_property strategy Performance_Explore $impl} err]} {
  puts "WARN: impl strategy: $err"
}
source [file join $script_dir route_margin.tcl]
rivet_route_margin $impl

reset_run synth_1
# Functional sim does not need a bitstream. Stop after route.
launch_runs impl_1 -to_step route_design -jobs 8
if {[catch {wait_on_run impl_1} err]} {
  puts "WARN: wait_on_run: $err"
}

set st   [get_property STATUS   $impl]
set prog [get_property PROGRESS $impl]
puts "impl_1 status=$st progress=$prog"
if {$prog ne "100%"} {
  puts "ERROR: impl_1 failed ($st). See $build_dir"
  catch {close_project}
  exit 1
}

open_run impl_1
lassign [rivet_design_timing] wns tns whs ths
puts "WNS=$wns ns  TNS=$tns ns  WHS=$whs ns"
if {$wns < 0.0} {
  puts "WARN: timing not met (WNS=$wns). Functional sim still exported."
}

file mkdir $sim_dir
write_verilog -force -mode funcsim $netlist_raw
rivet_strip_phy_modules $netlist_raw $netlist

if {![file exists $netlist] || [file size $netlist] < 100} {
  puts "ERROR: funcsim netlist missing or empty: $netlist"
  catch {close_project}
  exit 1
}

set nfh [open $netlist r]
set nbody [read $nfh]
close $nfh
set nphy [regexp -all {module\s+pcie_phy_0} $nbody]
if {$nphy > 0} {
  puts "WARN: $nphy leftover pcie_phy_0 module(s) in $netlist"
}

puts "PASS: funcsim netlist $netlist"
close_project
