# Out-of-context synthesis of rivet_pcie_ctrl for the gate-level UVM regression.
# Invoked from the repo root by run_regr.ps1 -Gate:
#
#   vivado -mode batch -nojournal -log <log> -source build/questa_regr/synth_gate.tcl \
#          -tclargs <gen> <lanes> <mode> <axi_w> <pipe_w> <outdir> <patched_rivet_mac.sv> [<patched_rivet_pcie_ctrl.sv>]
#
# Reads the same RTL as rtl/filelist_core.f (rivet_mac.sv replaced by the
# keep-patched copy so TB force/probe nets survive synthesis), synthesizes
# out-of-context with -flatten_hierarchy none (dut.u_tl_cfg / dut.u_mac /
# dut.g_rqNN.* hierarchical references in the TB must keep resolving), and
# writes <outdir>/rivet_pcie_ctrl.raw.v plus a synth.ok marker.
#
# LTSSM_TIMER_SCALE / N_TS1_POLLING must match the localparams in
# tb/uvm/rivet_tb_top.sv (lines 49-50): the LTSSM timeouts are baked into the
# netlist, and a scale mismatch would time out every link-up test.

set gen    [lindex $argv 0]
set lanes  [lindex $argv 1]
set mode   [lindex $argv 2]
set axiw   [lindex $argv 3]
set pw     [lindex $argv 4]
set outdir [lindex $argv 5]
set macsv  [lindex $argv 6]

set part xcvu9p-flga2104-2L-e

proc read_flist {f} {
  set out {}
  set fh [open $f r]
  while {[gets $fh line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string index $line 0] eq "#"} { continue }
    if {[string range $line 0 1] eq "-f"} {
      set sub [string trim [string range $line 2 end]]
      set out [concat $out [read_flist $sub]]
    } else {
      lappend out $line
    }
  }
  close $fh
  return $out
}

set files [read_flist rtl/filelist_core.f]
set idx [lsearch -exact $files rtl/pcie_ctrl/mac/rivet_mac.sv]
if {$idx < 0} { error "rivet_mac.sv not found in rtl/filelist_core.f" }
lset files $idx $macsv
# Optional 8th argument: keep-patched rivet_pcie_ctrl.sv (dll_to_tl_fc kept).
set ctrlsv [lindex $argv 7]
if {$ctrlsv ne ""} {
  set idx [lsearch -exact $files rtl/pcie_ctrl/rivet_pcie_ctrl.sv]
  if {$idx < 0} { error "rivet_pcie_ctrl.sv not found in rtl/filelist_core.f" }
  lset files $idx $ctrlsv
}

catch {set_property include_dirs [list third_party/ref/common_cells/include] [current_fileset]}
# NOTE: do NOT set verilog_define {SYNTHESIS} here — on Vivado 2024.2 it
# poisons the realtime engine init ("invalid command name rt-undefined"
# inside synth_design). The `ifndef SYNTHESIS blocks parse fine without it.

foreach f $files {
  if {![file exists $f]} { error "missing RTL source: $f" }
  read_verilog -sv $f
}

puts "GATE-SYNTH: reading [llength $files] files, synth OOC gen=$gen lanes=$lanes mode=$mode axi=$axiw pipe=$pw"

synth_design -top rivet_pcie_ctrl -part $part -mode out_of_context \
  -flatten_hierarchy none \
  -generic MODE=$mode -generic GEN=$gen -generic LANES=$lanes \
  -generic AXI_DATA_WIDTH=$axiw -generic PIPE_DATA_WIDTH=$pw \
  -generic LTSSM_TIMER_SCALE=500 -generic N_TS1_POLLING=32

write_verilog -force [file join $outdir rivet_pcie_ctrl.raw.v]

set fh [open [file join $outdir synth.ok] w]
puts $fh "gen=$gen lanes=$lanes mode=$mode axi=$axiw pipe=$pw"
close $fh
puts "GATE-SYNTH OK gen=$gen lanes=$lanes mode=$mode"
