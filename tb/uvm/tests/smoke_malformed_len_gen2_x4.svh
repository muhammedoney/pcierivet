// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: requests whose Length or TD disagrees with what was received are
// Malformed: dropped, no Completion, Fatal Error Detected (2.2.2, 2.2.3).
class smoke_malformed_len_gen2_x4 extends rivet_base_test;
  `uvm_component_utils(smoke_malformed_len_gen2_x4)
  rivet_malformed_seq vseq;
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
    vseq = rivet_malformed_seq::type_id::create("malformed");
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask
  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.ur_done)
      `uvm_error(get_type_name(), "The Malformed walk did not finish")
    if (vseq.n_malf != 2)
      `uvm_error(get_type_name(), $sformatf("%0d of 2 Malformed requests reported as expected", vseq.n_malf))
  endfunction
endclass : smoke_malformed_len_gen2_x4
