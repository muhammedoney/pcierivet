# QuestaSim UVM compile order, gate-level variant (scripts/regr/run_regr.ps1 -Gate).
# Identical to filelist_uvm.f except rtl/filelist_core.f is gone: the DUT is
# the post-synthesis rivet_pcie_ctrl netlist, which run_regr.ps1 passes
# on the vlog command line after this -f (one netlist per GEN/LANES/MODE).
# rivet_pkg must stay: the TB and UVM sequences import it.

rtl/pcie_ctrl/rivet_pkg.sv

rtl/interfaces/rivet_pipe_if.sv
rtl/interfaces/rivet_link_status_if.sv
rtl/interfaces/rivet_axi_st_if.sv
rtl/interfaces/rivet_cfg_mgmt_if.sv
rtl/interfaces/rivet_companion_if.sv
rtl/interfaces/rivet_interrupt_if.sv
tb/common/rivet_blk_model_pkg.sv
tb/common/rivet_eq_model_pkg.sv
tb/uvm/rivet_uvm_pkg.sv
tb/uvm/agents/rivet_pipe_channel.sv
tb/uvm/agents/rivet_pipe_power.sv
tb/uvm/rivet_tb_top.sv
