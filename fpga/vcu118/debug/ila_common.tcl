# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Shared by the trigger scripts in this directory. Each script names the ILA
# probes it uses; rivet_ila_require stops with a message if one of them is not
# in the probes file (.ltx) of the image, so a stale or mismatched .ltx is
# caught before any trigger is armed.
#
# The .ltx is, in order: $::rivet_ltx if set, the PROBES.FILE of the current
# hardware device in the hardware manager, or the default implementation
# output fpga/vcu118/build/rivet_vcu118.runs/impl_1/rivet_vcu118_ep.ltx.
# With ::rivet_ila_check_only set, the scripts check the names and return
# without touching hardware (check_ltx.tcl does this in batch mode).

proc rivet_ila_ltx {} {
  if {[info exists ::rivet_ltx] && $::rivet_ltx ne ""} {
    return [file normalize $::rivet_ltx]
  }
  if {![catch {current_hw_device} dev] && $dev ne ""} {
    set f [get_property PROBES.FILE $dev]
    if {$f ne ""} {
      return [file normalize $f]
    }
  }
  set here [file dirname [file normalize [info script]]]
  return [file normalize [file join $here .. build rivet_vcu118.runs impl_1 rivet_vcu118_ep.ltx]]
}

# Probe names in the .ltx, without bus ranges.
proc rivet_ila_ltx_probes {ltx} {
  if {![file exists $ltx]} {
    error "ILA probes file not found: $ltx (implement the image, or set ::rivet_ltx)"
  }
  set fh [open $ltx r]
  set text [read $fh]
  close $fh
  set names [list]
  foreach {- name} [regexp -all -inline {"name"\s*:\s*"([^"]+)"} $text] {
    lappend names [regsub {\[[0-9]+(:[0-9]+)?\]$} $name ""]
  }
  return [lsort -unique $names]
}

proc rivet_ila_require {script probes} {
  set ltx [rivet_ila_ltx]
  set have [rivet_ila_ltx_probes $ltx]
  set missing [list]
  foreach p $probes {
    if {[lsearch -exact $have $p] < 0} {
      lappend missing $p
    }
  }
  if {[llength $missing] > 0} {
    error "$script: probe(s) [join $missing {, }] not in $ltx. Rebuild the image or load the .ltx that came with the bitstream."
  }
  puts "$script: probes found in $ltx: [join $probes {, }]"
  return [expr {![info exists ::rivet_ila_check_only] || !$::rivet_ila_check_only}]
}

# The link ILA in the programmed device (hw_ila_1 when it is the only core).
proc rivet_ila_core {} {
  set ilas [get_hw_ilas -quiet -of_objects [current_hw_device] -filter {CELL_NAME =~ "*u_ila*"}]
  if {[llength $ilas] == 0} {
    set ilas [get_hw_ilas -quiet hw_ila_1]
  }
  if {[llength $ilas] == 0} {
    error "no link ILA in the current hardware device: program it and refresh_hw_device first"
  }
  return [lindex $ilas 0]
}

# Clear every compare, set the given ones, AND them, place the trigger and arm.
# compares: list of {probe value}, value as TRIGGER_COMPARE_VALUE wants it.
proc rivet_ila_arm {compares position} {
  set ila [rivet_ila_core]
  foreach p [get_hw_probes -of_objects $ila] {
    set w [get_property WIDTH $p]
    set_property TRIGGER_COMPARE_VALUE "eq${w}'h[string repeat X [expr {($w + 3) / 4}]]" $p
  }
  foreach c $compares {
    lassign $c name value
    set p [get_hw_probes -of_objects $ila -filter "NAME =~ \"*$name\""]
    if {[llength $p] != 1} {
      error "probe $name matches [llength $p] probes in $ila"
    }
    set_property TRIGGER_COMPARE_VALUE $value $p
  }
  set_property CONTROL.TRIGGER_CONDITION AND $ila
  set_property CONTROL.TRIGGER_POSITION $position $ila
  set_property CONTROL.DATA_DEPTH 8192 $ila
  run_hw_ila $ila
  puts "armed $ila: [join $compares {; }] (trigger at sample $position of 8192)"
}
