// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Base for the physical-layer tests (rivet_pipe_channel + rivet_phy_vseq).
// Subclasses set channel knobs in configure() and add their own checks in
// check_phy(). Common checks: Gen2 x4 at L0, every MemWr accepted with no
// replay, every MemRd completed, no DUT NAK, no Recovery after L0 at Gen2.

class rivet_phy_base_test extends rivet_base_test;
  `uvm_component_utils(rivet_phy_base_test)

  int unsigned soak_cycles = 0;
  int unsigned burst_n     = 8;
  bit          do_rd       = 1;
  rivet_phy_vseq vseq;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  virtual function void configure();
  endfunction

  function void build_phase(uvm_phase phase);
    lanes = 4;
    gen   = 2;
    // A real partner sends SKP ordered sets (1180 to 1538 symbol times).
    uvm_config_db#(int unsigned)::set(null, "*", "peer_skp_interval", 1180);
    configure();
    uvm_config_db#(int unsigned)::set(this, "*", "lanes", lanes);
    uvm_config_db#(int unsigned)::set(this, "*", "gen", gen);
    uvm_config_db#(uvm_active_passive_enum)::set(this, "env.pipe_agent", "is_active", UVM_PASSIVE);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "ltssm_peer_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "dllp_fc_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.ltssm_peer", "speed_change_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.dllp_mon", "dllp_mon_enable", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "ltssm_l0_mode", 1'b1);
    uvm_config_db#(bit)::set(this, "env.scoreboard", "tlp_require_rc", do_rd);
    super.build_phase(phase);
  endfunction

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    vseq = rivet_phy_vseq::type_id::create("phy_vseq");
    vseq.soak_cycles = soak_cycles;
    vseq.burst_n     = burst_n;
    vseq.do_rd       = do_rd;
    vseq.wr_wait_cycles = 200_000;
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  virtual function void check_phy();
  endfunction

  function int unsigned stat(string name);
    return vseq.stat(name);
  endfunction

  function void check_phase(uvm_phase phase);
    int unsigned n;
    super.check_phase(phase);
    n = vseq.rounds * vseq.burst_n;
    if (!vseq.back_in_l0)
      `uvm_error(get_type_name(), "Link is not in L0 at the end of the test")
    if ((vseq.width_at_l0 != 4) || (vseq.rate_at_l0 != 3'd1))
      `uvm_error(get_type_name(), $sformatf("Link trained x%0d rate=%0d, expected x4 Gen2",
                 vseq.width_at_l0, vseq.rate_at_l0))
    // The partner accepts every DUT TLP: n MemWr, and n MemRd if reads ran.
    if (stat("peer_stat_rx_accepted") != (do_rd ? 2 * n : n))
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d DUT TLPs, expected %0d",
                 stat("peer_stat_rx_accepted"), do_rd ? 2 * n : n))
    if (stat("peer_stat_dut_dup") != 0)
      `uvm_error(get_type_name(), $sformatf("DUT replayed %0d TLPs (lost ACKs?)",
                 stat("peer_stat_dut_dup")))
    if (env.scoreboard.tlp_rc_matched != (do_rd ? n : 0))
      `uvm_error(get_type_name(), $sformatf("RC completions matched %0d, expected %0d",
                 env.scoreboard.tlp_rc_matched, do_rd ? n : 0))
    if (stat("peer_stat_fc_err") != 0)
      `uvm_error(get_type_name(), $sformatf("DUT sent %0d TLPs beyond its credits",
                 stat("peer_stat_fc_err")))
    if (env.scoreboard.dllp_dut_nak != 0)
      `uvm_error(get_type_name(), $sformatf("DUT sent %0d NAKs (received TLP corrupted)",
                 env.scoreboard.dllp_dut_nak))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Recovery entered %0d times after L0",
                 vseq.recovery_entries))
    if (stat("peer_stat_skp_sent") == 0)
      `uvm_error(get_type_name(), "Peer sent no SKP ordered sets")
    check_phy();
  endfunction
endclass : rivet_phy_base_test
