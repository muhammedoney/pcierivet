# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Quartus project for the Stratix 10 GX H-tile kit DK-DEV-1SGX-H-A,
# device 1SG280HU2F50E2VG. Gen2 x4 Endpoint: soft controller, H-tile
# Native PHY in PIPE mode, fPLL, and Reset Release IP.
#
#   quartus_sh -t fpga/s10gx/create_project.tcl
#   fpga\s10gx\create_project.cmd

set script_dir [file normalize [file dirname [info script]]]
set repo_root  [file normalize [file join $script_dir .. ..]]
set build_dir  [file join $script_dir build]
set part       1SG280HU2F50E2VG
set families {
  "Stratix 10"
  "Stratix 10 FPGA"
}

proc rivet_patch_cdc_2phase {src build regs_svh} {
  set dst_dir [file join $build src]
  set inc_dir [file join $dst_dir common_cells]
  file mkdir $inc_dir
  set dst [file join $dst_dir cc_cdc_2phase.sv]
  set fh [open $src r]
  set text [read $fh]
  close $fh
  if {![string match "*data_t'('0)*" $text]} {
    error "cc_cdc_2phase.sv no longer contains data_t'('0); update the Quartus patch"
  }
  if {![string match {*`include "common_cells/registers.svh"*} $text]} {
    error "cc_cdc_2phase.sv no longer includes common_cells/registers.svh; update the Quartus patch"
  }
  set text [string map [list {data_t'('0)} {'0}] $text]
  set out [open $dst w]
  puts -nonewline $out $text
  close $out
  file copy -force $regs_svh [file join $inc_dir registers.svh]
  return [file normalize $dst]
}

proc rivet_add_filelist {repo listfile build regs_svh} {
  set fh [open $listfile r]
  while {[gets $fh line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string match "#*" $line]} {
      continue
    }
    if {[string match "-f *" $line]} {
      set sub [string trim [string range $line 3 end]]
      rivet_add_filelist $repo [file join $repo $sub] $build $regs_svh
      continue
    }
    set path [file normalize [file join $repo $line]]
    if {![file exists $path]} {
      close $fh
      error "missing source: $path"
    }
    if {[string match *cc_cdc_2phase.sv $path]} {
      set path [rivet_patch_cdc_2phase $path $build $regs_svh]
    }
    if {[string match *.sv $path]} {
      set_global_assignment -name SYSTEMVERILOG_FILE $path
    } else {
      set_global_assignment -name VERILOG_FILE $path
    }
  }
  close $fh
}

proc rivet_quartus_root {} {
  if {[info exists ::env(QUARTUS_ROOTDIR)] && $::env(QUARTUS_ROOTDIR) ne ""} {
    return $::env(QUARTUS_ROOTDIR)
  }
  set root [file dirname [file dirname [info nameofexecutable]]]
  set ::env(QUARTUS_ROOTDIR) $root
  return $root
}

proc rivet_exec_log {args} {
  set log [lindex $args end]
  set cmd [lrange $args 0 end-1]
  if {[catch {exec {*}$cmd > $log 2>@1} err]} {
    set fh [open $log r]
    set text [read $fh]
    close $fh
    error "$err\n$text"
  }
}

# Generate the H-tile PHY, fPLL, and Reset Release IP when the wrappers
# are missing. qsys must open the project itself, so the caller closes it.
proc rivet_ensure_phy {qpf script_dir build_dir} {
  set ip_root [file join $build_dir ip ip rivet_s10_phy]
  set phy_v [file join $ip_root rivet_s10_phy_phy synth rivet_s10_phy_phy.v]
  set pll_v [file join $ip_root rivet_s10_phy_pll synth rivet_s10_phy_pll.v]
  set rst_v [file join $ip_root rivet_s10_phy_reset_release synth rivet_s10_phy_reset_release.v]
  if {[file exists $phy_v] && [file exists $pll_v] && [file exists $rst_v]} {
    puts "rivet: H-tile PHY IP already generated"
    return
  }
  set qbin [file join [rivet_quartus_root] sopc_builder bin]
  set qsys [file join $qbin qsys-script.exe]
  set qgen [file join $qbin qsys-generate.exe]
  if {![file exists $qsys] || ![file exists $qgen]} {
    error "qsys-script not found under [file join [rivet_quartus_root] sopc_builder bin]"
  }
  puts "rivet: generating H-tile PHY IP"
  rivet_exec_log $qsys --quartus-project=$qpf \
    --script=[file join $script_dir ip create_phy.tcl] \
    [file join $build_dir phy_qsys.log]
  foreach ip {rivet_s10_phy_phy rivet_s10_phy_pll rivet_s10_phy_reset_release} {
    puts "rivet: qsys-generate $ip"
    rivet_exec_log $qgen --synthesis=VERILOG --quartus-project=$qpf \
      [file join $ip_root ${ip}.ip] \
      [file join $build_dir phy_gen_${ip}.log]
  }
}

proc rivet_edge_pin {port pin iostd} {
  set_location_assignment $pin -to $port
  set_instance_assignment -name IO_STANDARD $iostd -to $port
}

file mkdir $build_dir
package require ::quartus::project
cd $build_dir
catch {project_close}

set proj_err ""
set proj_ok 0
set family_used ""
foreach family $families {
  if {![catch {project_new -family $family -part $part -overwrite rivet_s10gx} proj_err]} {
    set proj_ok 1
    set family_used $family
    break
  }
  puts "WARN: project_new -family \"$family\" failed: $proj_err"
}
if {!$proj_ok} {
  error "project_new failed for $part:\n$proj_err"
}
puts "rivet: family $family_used part $part"

set_global_assignment -name FAMILY $family_used
set_global_assignment -name DEVICE $part
set_global_assignment -name TOP_LEVEL_ENTITY rivet_s10gx_ep
set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files
set_global_assignment -name VERILOG_INPUT_VERSION SYSTEMVERILOG_2009
set_global_assignment -name VERILOG_MACRO SYNTHESIS
set_global_assignment -name MIN_CORE_JUNCTION_TEMP 0
set_global_assignment -name MAX_CORE_JUNCTION_TEMP 100
set_global_assignment -name NUM_PARALLEL_PROCESSORS ALL
set_global_assignment -name OPTIMIZATION_TECHNIQUE SPEED
set_global_assignment -name OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"
set_global_assignment -name DEVICE_INITIALIZATION_CLOCK OSC_CLK_1_125MHZ
set_global_assignment -name PRESERVE_UNUSED_XCVR_CHANNEL ON

set qpf [file join $build_dir rivet_s10gx.qpf]
project_close
rivet_ensure_phy $qpf $script_dir $build_dir
project_open $qpf

set_global_assignment -name SEARCH_PATH [file normalize [file join $build_dir src]]
set_global_assignment -name SEARCH_PATH [file normalize [file join $repo_root rtl pcie_ctrl]]

set regs_svh [file normalize [file join $script_dir include common_cells registers.svh]]
rivet_add_filelist $repo_root [file join $repo_root rtl filelist_core.f] $build_dir $regs_svh
set_global_assignment -name SYSTEMVERILOG_FILE \
  [file normalize [file join $repo_root rtl phy stratix rivet_pcie_phy_s10.sv]]
set_global_assignment -name SYSTEMVERILOG_FILE \
  [file normalize [file join $script_dir rtl rivet_s10gx_ep.sv]]
set_global_assignment -name SDC_FILE \
  [file normalize [file join $script_dir constraints s10gx_ctrl.sdc]]

# Pre-generated QIP, not IP_FILE. IP_FILE makes Quartus Pro try to
# rebuild the Platform Designer system and fails with "insert auto fabric"
# because create_phy.tcl's .qsys is only the generator shell.
set_global_assignment -name PROJECT_IP_REGENERATION_POLICY NEVER_REGENERATE_IP
set ip_root [file normalize [file join $build_dir ip ip rivet_s10_phy]]
foreach ip {rivet_s10_phy_phy rivet_s10_phy_pll rivet_s10_phy_reset_release} {
  set_global_assignment -name QIP_FILE [file join $ip_root $ip ${ip}.qip]
}

# PCIe edge, lanes 0-3. Differential complements are the (n) pins.
rivet_edge_pin refclk PIN_AK41 HCSL
set_location_assignment PIN_AK40 -to "refclk(n)"
rivet_edge_pin perst_n PIN_AJ34 "3.0-V LVCMOS"

foreach {idx pin} {0 PIN_BJ46 1 PIN_BF45 2 PIN_BG47 3 PIN_BE47} {
  rivet_edge_pin tx_serial\[$idx\] $pin "HIGH SPEED DIFFERENTIAL I/O"
}
foreach {idx pin} {0 PIN_BH41 1 PIN_BJ43 2 PIN_BG43 3 PIN_BE43} {
  rivet_edge_pin rx_serial\[$idx\] $pin "HIGH SPEED DIFFERENTIAL I/O"
}
foreach {idx pin} {0 PIN_B19 1 PIN_E17 2 PIN_D18 3 PIN_D19} {
  rivet_edge_pin led\[$idx\] $pin "1.8 V"
}

project_close
puts "PASS: Quartus project $qpf"
puts "Next: fpga\\s10gx\\impl.cmd"
