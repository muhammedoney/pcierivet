# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Compile the Stratix 10 controller-only project: synthesis, fit, timing, assembly.
# Does not create the project. A missing license fails synthesis.
#
#   fpga\s10gx\impl.cmd

# Line-buffer so batch progress shows in the console as each stage runs.
fconfigure stdout -buffering line
fconfigure stderr -buffering line

set script_dir [file normalize [file dirname [info script]]]
set qpf [file join $script_dir build rivet_s10gx.qpf]

if {![file exists $qpf]} {
  error "Missing $qpf. Run create_project.cmd first."
}

package require ::quartus::flow
project_open $qpf
foreach tool {syn fit sta asm} {
  puts "rivet: execute_module $tool"
  if {[catch {execute_module -tool $tool} err]} {
    project_close
    error "Quartus $tool failed: $err"
  }
}
project_close
puts "PASS: Quartus bitstream complete"
puts "Project: $qpf"
