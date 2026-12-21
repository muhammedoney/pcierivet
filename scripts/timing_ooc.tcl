# Out-of-context timing check of rivet_pcie_ctrl: synthesize, place and
# report setup slack at the PIPE clock rate, without the board shell.
# Much faster than a full VCU118 implementation; use it while closing
# timing, then confirm with the full build.
#
#   vivado -mode batch -source scripts/timing_ooc.tcl -tclargs <outdir> [gen] [period_ns] [mode] [retime] [flow]
#   flow: quick (default; place + phys_opt, no route) or full (the VCU118
#   Performance_Explore steps: Explore place, AggressiveExplore phys_opt,
#   route, post-route phys_opt)
#
# Defaults: gen 2 (x4, 16-bit PIPE, 64-bit AXI), period 4.000 ns, mode 0 (EP).
# Writes <outdir>/summary.txt (WNS, TNS, failing endpoints) and
# <outdir>/failing.txt (one line per failing endpoint: slack, start, end,
# logic levels). Run from the repository root.

set outdir [lindex $argv 0]
set gen    [expr {[llength $argv] > 1 ? [lindex $argv 1] : 2}]
set period [expr {[llength $argv] > 2 ? [lindex $argv 2] : 4.000}]
set mode   [expr {[llength $argv] > 3 ? [lindex $argv 3] : 0}]
set retime [expr {[llength $argv] > 4 ? [lindex $argv 4] : 0}]
set flow   [expr {[llength $argv] > 5 ? [lindex $argv 5] : "quick"}]
file mkdir $outdir

switch $gen {
  2 { set axiw 64;  set pw 16 }
  3 { set axiw 128; set pw 32 }
  4 { set axiw 256; set pw 64 }
  default { error "gen must be 2, 3 or 4" }
}

proc read_flist {f} {
  set out {}
  set fh [open $f r]
  while {[gets $fh line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string index $line 0] eq "#"} { continue }
    if {[string range $line 0 1] eq "-f"} {
      set out [concat $out [read_flist [string trim [string range $line 2 end]]]]
    } else {
      lappend out $line
    }
  }
  close $fh
  return $out
}

create_project -in_memory -part xcvu9p-flga2104-2L-e
catch {set_property include_dirs [list third_party/ref/common_cells/include rtl/pcie_ctrl] [current_fileset]}
foreach f [read_flist rtl/filelist_core.f] { read_verilog -sv $f }

set synth_opts {}
if {$retime} { lappend synth_opts -retiming }
synth_design -top rivet_pcie_ctrl -mode out_of_context -flatten_hierarchy rebuilt \
  -generic MODE=$mode -generic GEN=$gen -generic LANES=4 \
  -generic AXI_DATA_WIDTH=$axiw -generic PIPE_DATA_WIDTH=$pw {*}$synth_opts

# On the VCU118 both clocks come from the same PHY output (txoutclk).
create_clock -period $period -name pclk [get_ports pclk]
create_clock -period $period -name uclk [get_ports user_clk]
set_clock_groups -asynchronous -group pclk -group uclk
# Keep I/O out of the picture: the shell registers the PIPE and AXI ports.
set_false_path -from [all_inputs]
set_false_path -to   [all_outputs]

if {$flow eq "full"} {
  opt_design -directive Explore
  place_design -directive Explore
  phys_opt_design -directive AggressiveExplore
  route_design -directive Explore
  phys_opt_design -directive AggressiveExplore
} else {
  opt_design
  place_design
  phys_opt_design
}

set fails [get_timing_paths -max_paths 5000 -nworst 1 -slack_lesser_than 0]
set f [open [file join $outdir failing.txt] w]
foreach p $fails {
  puts $f "[get_property SLACK $p] [get_property STARTPOINT_PIN $p] [get_property ENDPOINT_PIN $p] [get_property LOGIC_LEVELS $p]"
}
close $f
set worst [lindex [get_timing_paths -max_paths 1 -nworst 1] 0]
set wns [get_property SLACK $worst]
set f [open [file join $outdir summary.txt] w]
puts $f "gen=$gen mode=$mode period=$period flow=$flow WNS=$wns failing=[llength $fails] worst_levels=[get_property LOGIC_LEVELS $worst]"
close $f
report_timing -max_paths 30 -nworst 1 -file [file join $outdir paths.txt]
report_utilization -file [file join $outdir util.txt]
puts "OOC_TIMING gen=$gen WNS=$wns failing=[llength $fails]"
exit 0
