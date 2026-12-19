// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: after a host-style enumeration, the requests the endpoint does
// not support (rivet_ur_seq): configuration requests to functions 1-7, IO,
// and memory outside BAR0, each completed with UR.

class smoke_ur_gen2_x4 extends rivet_base_test;
  `uvm_component_utils(smoke_ur_gen2_x4)

  rivet_ur_seq vseq;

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
    vseq = rivet_ur_seq::type_id::create("ur");
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.ur_done)
      `uvm_error(get_type_name(), "The UR walk did not finish")
    if (vseq.n_ur != 6)
      `uvm_error(get_type_name(), $sformatf("%0d of 6 UR completions as expected", vseq.n_ur))
  endfunction
endclass : smoke_ur_gen2_x4
