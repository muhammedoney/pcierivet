# Generate the PG213 example (AMD Root Port model and Endpoint) at 8.0 and
# 16.0 GT/s, x4, with its Questa scripts. Vivado 2024.2. The PCIe block of the
# VU9P stops at 8.0 GT/s, so 16.0 GT/s uses the PCIE4C block of a VU37P; the
# part makes no difference to the simulation. Output stays under $HOME/vivado (or
# RIVET_VIVADO_OUT) and is not committed.
#
#   vivado -mode batch -source scripts/gen_pg213_speed.tcl [-tclargs gen3|gen4]
#
# RIVET_QUESTA_SIMLIB: compile_simlib output, for the exported scripts.

if {[info exists ::env(RIVET_VIVADO_OUT)]} {
  set out_root [file normalize $::env(RIVET_VIVADO_OUT)]
} else {
  set out_root [file join [file normalize ~] vivado]
}

proc rivet_set {ip name value} {
  if {[catch {set_property CONFIG.$name $value $ip} err]} {
    set legal ""
    catch {set legal [list_property_value CONFIG.$name $ip]}
    puts "PG213 FAIL: CONFIG.$name=$value rejected ($err); legal: $legal"
    exit 1
  }
}

proc rivet_make {tag speed width part vlnv} {
  global out_root
  set proj_dir [file join $out_root "rivet_pg213_${tag}"]
  set ex_dir   [file join $out_root "rivet_pg213_${tag}_ex"]
  create_project "rivet_pg213_${tag}" $proj_dir -part $part -force
  set_property target_language Verilog [current_project]
  create_ip -name $vlnv -vendor xilinx.com -library ip -module_name pcie4_uscale_plus_0
  set ip [get_ips pcie4_uscale_plus_0]
  rivet_set $ip mode_selection             Advanced
  rivet_set $ip PL_LINK_CAP_MAX_LINK_WIDTH X4
  rivet_set $ip PL_LINK_CAP_MAX_LINK_SPEED $speed
  rivet_set $ip axisten_if_width           $width
  foreach p {PL_LINK_CAP_MAX_LINK_WIDTH PL_LINK_CAP_MAX_LINK_SPEED axisten_if_width axisten_freq} {
    catch {puts "PG213 $tag $p=[get_property CONFIG.$p $ip]"}
  }
  generate_target {instantiation_template synthesis simulation} $ip
  open_example_project -force -dir $ex_dir -in_process $ip
  puts "PG213 $tag example [get_property DIRECTORY [current_project]]"
  generate_target {synthesis simulation} [get_ips]
  export_ip_user_files -of_objects [get_ips] -no_script -force -quiet
  update_compile_order -fileset sim_1
  set args [list -simulator questa \
    -directory [file join $out_root "rivet_pg213_${tag}_sim"] -force]
  if {[info exists ::env(RIVET_QUESTA_SIMLIB)]} {
    lappend args -lib_map_path [file normalize $::env(RIVET_QUESTA_SIMLIB)]
  }
  export_simulation {*}$args
  puts "PG213 PASS $tag"
  close_project
  catch {close_project}
}

set tags [expr {[llength $argv] ? $argv : {gen3 gen4}}]
foreach tag $tags {
  switch $tag {
    gen3    {rivet_make gen3 8.0_GT/s 128_bit xcvu9p-flga2104-2L-e pcie4_uscale_plus}
    gen4    {rivet_make gen4 16.0_GT/s 256_bit xcvu37p-fsvh2892-2L-e pcie4c_uscale_plus}
    default {puts "PG213 FAIL: unknown speed $tag"; exit 1}
  }
}
