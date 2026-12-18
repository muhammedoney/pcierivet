// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Base for the data link fault tests (rivet_dl_fault_vseq). Subclasses pick
// the fault in configure() and add their own checks in check_fault().

class rivet_dl_fault_base_test extends rivet_base_test;
  `uvm_component_utils(rivet_dl_fault_base_test)

  rivet_dl_fault_vseq::fault_e fault = rivet_dl_fault_vseq::F_LCRC;
  int unsigned ack_drop = 2;
  rivet_dl_fault_vseq vseq;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void configure();
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    gen   = 2;
    configure();
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "tlp_cpld_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "tlp_memrd_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    if (fault == rivet_dl_fault_vseq::F_LCRC)
      uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_rc", 1'b1);
    if (fault == rivet_dl_fault_vseq::F_SEQ_DUP)
      uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_cc", 1'b1);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_dl_fault_vseq::type_id::create("dl_fault_vseq");
    vseq.fault    = fault;
    vseq.ack_drop = ack_drop;
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  virtual function void check_fault();
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.back_in_l0)
      `uvm_error(get_type_name(), "Link is not in L0 at the end of the test")
    check_fault();
  endfunction

  function int unsigned peer_stat(string name);
    return vseq.peer_stat(name);
  endfunction
endclass : rivet_dl_fault_base_test
