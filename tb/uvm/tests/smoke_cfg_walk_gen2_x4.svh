// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: the link partner enumerates the endpoint as a host does
// (rivet_cfg_walk_seq). Required capabilities: PM, MSI, PCI Express.

class smoke_cfg_walk_gen2_x4 extends rivet_base_test;
  `uvm_component_utils(smoke_cfg_walk_gen2_x4)

  rivet_cfg_walk_seq vseq;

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
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "speed_change_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_cfg_walk_seq::type_id::create("cfg_walk");
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  function void check_phase(uvm_phase phase);
    bit [7:0] need[3] = '{8'h01, 8'h05, 8'h10};
    super.check_phase(phase);
    if (!vseq.walk_done)
      `uvm_error(get_type_name(), "The walk did not finish")
    if (vseq.n_req < 40)
      `uvm_error(get_type_name(), $sformatf("Only %0d configuration requests sent", vseq.n_req))
    foreach (need[i]) begin
      bit found;
      found = 1'b0;
      foreach (vseq.cap_ids[k]) if (vseq.cap_ids[k] == need[i]) found = 1'b1;
      if (!found)
        `uvm_error(get_type_name(), $sformatf("Capability 0x%02h not in the list %p", need[i], vseq.cap_ids))
    end
  endfunction
endclass : smoke_cfg_walk_gen2_x4
