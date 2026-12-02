# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Build the Stratix 10 H-tile PCIe PIPE PHY system for DK-DEV-1SGX-H-A:
#   L/H-Tile Native PHY (PCIe PIPE Gen2 x4, 16-bit, 100 MHz refclk)
#   H-tile fPLL (PCIe Gen2, bonding clocks, pipe hclk)
#   Reset Release IP
#
# Generated files land in fpga/s10gx/build/ip (gitignored).
#   qsys-script --script=fpga/s10gx/ip/create_phy.tcl

package require -exact qsys 19.1

set script_dir [file dirname [info script]]
if {![file exists [file join $script_dir create_phy.tcl]]} {
  set script_dir [file join [pwd] fpga s10gx ip]
}
set build_ip [file join $script_dir .. build ip]
file mkdir $build_ip
puts "rivet: build_ip $build_ip"

set qroot $env(QUARTUS_ROOTDIR)
set preset [file join $qroot .. ip altera alt_xcvr \
  altera_xcvr_native_phy altera_xcvr_native_s10_htile presets \
  PCIe_PIPE_Gen2x8_Native.qprs]
if {![file exists $preset]} {
  error "missing Native PHY preset: $preset"
}

proc rivet_quote_field {line key} {
  set token "$key=\""
  set i [string first $token $line]
  if {$i < 0} {
    return ""
  }
  set i [expr {$i + [string length $token]}]
  set j [string first "\"" $line $i]
  if {$j < 0} {
    return ""
  }
  return [string range $line $i [expr {$j - 1}]]
}

proc rivet_load_qprs {path} {
  set fh [open $path r]
  set text [read $fh]
  close $fh
  puts "rivet: preset bytes [string length $text]"
  set pairs {}
  set pending_name ""
  foreach line [split $text \n] {
    set name [rivet_quote_field $line name]
    set value [rivet_quote_field $line value]
    if {[string length $name]} {
      set pending_name $name
    }
    if {[string length $pending_name] && [string first {value=} $line] >= 0} {
      lappend pairs $pending_name $value
      set pending_name ""
    }
  }
  return $pairs
}

set_project_property DEVICE 1SG280HU2F50E2VG
set_project_property DEVICE_FAMILY "Stratix 10"
set_project_property HIDE_FROM_IP_CATALOG {true}

create_system rivet_s10_phy

add_instance phy altera_xcvr_native_s10_htile
set_instance_parameter_value phy device 1SG280HU2F50E2VG
set_instance_parameter_value phy device_family {Stratix 10}
set applied 0
set skipped 0
foreach {name value} [rivet_load_qprs $preset] {
  if {[string equal $name device] || [string equal $name device_family] || \
      [string equal $name base_device] || [string equal $name device_die_types] || \
      [string equal $name device_die_revisions]} {
    continue
  }
  if {[string equal $name channels]} {
    set value 4
  } elseif {[string equal $name enable_split_interface]} {
    set value 0
  } elseif {[string equal $name hip_channels]} {
    set value x4
  }
  if {[catch {set_instance_parameter_value phy $name $value} err]} {
    incr skipped
  } else {
    incr applied
  }
}
puts "rivet: phy preset parameters applied=$applied skipped=$skipped"
puts "rivet: phy device [get_instance_parameter_value phy device]"
puts "rivet: phy protocol [get_instance_parameter_value phy protocol_mode]"
puts "rivet: phy channels [get_instance_parameter_value phy channels]"

add_instance pll altera_xcvr_fpll_s10_htile
set_instance_parameter_value pll device 1SG280HU2F50E2VG
set_instance_parameter_value pll device_family {Stratix 10}
set_instance_parameter_value pll set_primary_use 2
set_instance_parameter_value pll set_prot_mode 2
set_instance_parameter_value pll set_bw_sel high
set_instance_parameter_value pll set_output_clock_frequency 2500.0
set_instance_parameter_value pll set_auto_reference_clock_frequency 100.0
set_instance_parameter_value pll set_enable_hclk_out 1
set_instance_parameter_value pll enable_mcgb 1
set_instance_parameter_value pll enable_mcgb_pcie_clksw 1
set_instance_parameter_value pll enable_bonding_clks 1
set_instance_parameter_value pll pma_width 20

add_instance reset_release altera_s10_user_rst_clkgate

set_instance_property phy AUTO_EXPORT true
set_instance_property pll AUTO_EXPORT true
set_instance_property reset_release AUTO_EXPORT true

sync_sysinfo_parameters
set qsys_path [file join $build_ip rivet_s10_phy.qsys]
save_system $qsys_path
puts "PASS: wrote $qsys_path"

puts "---- phy interfaces ----"
foreach iface [get_instance_interfaces phy] {
  puts "phy.$iface"
}
puts "---- pll interfaces ----"
foreach iface [get_instance_interfaces pll] {
  puts "pll.$iface"
}
puts "---- reset_release interfaces ----"
foreach iface [get_instance_interfaces reset_release] {
  puts "reset_release.$iface"
}
