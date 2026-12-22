// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: a configuration read right after the link comes up, from power-on
// and from a Hot Reset, gets its completion (rivet_early_cfg_vseq).

class smoke_cfg_early_gen2_x4 extends rivet_base_test;
  `uvm_component_utils(smoke_cfg_early_gen2_x4)

  rivet_early_cfg_vseq vseq;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    gen   = 2;
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skp_interval", 1180);
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "hot_reset_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "speed_change_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_early_cfg_vseq::type_id::create("early_cfg");
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.walk_done)
      `uvm_error(get_type_name(), "The reads did not finish")
    `uvm_info(get_type_name(), $sformatf("completion %0d and %0d pclk after link up", vseq.cyc_first, vseq.cyc_after_reset), UVM_LOW)
    if ((vseq.id_first !== 32'hA5E0_10EE) || (vseq.id_after_reset !== 32'hA5E0_10EE))
      `uvm_error(get_type_name(), $sformatf("DW0 reads 0x%08h and after Hot Reset 0x%08h, expected 0xA5E0_10EE", vseq.id_first, vseq.id_after_reset))
  endfunction
endclass : smoke_cfg_early_gen2_x4
