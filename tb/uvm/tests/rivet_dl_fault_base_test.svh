// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Base for the data link fault tests (rivet_dl_fault_vseq). Subclasses pick
// the fault in configure() and add their own checks in check_fault().

class rivet_dl_fault_base_test extends rivet_base_test;
  `uvm_component_utils(rivet_dl_fault_base_test)

  rivet_dl_fault_vseq::fault_e fault = rivet_dl_fault_vseq::F_LCRC;
  int unsigned ack_drop = 2;
  int unsigned roll_n   = 1;
  int unsigned burst_n  = 8;
  int unsigned burst_dw = 16;
  bit          expect_replay = 1;
  bit          err_msg_en    = 0;  // enable the error Messages in Device Control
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

  // Pulses of the DUT's dbg_dl_event_o, per bit: LCRC error, NAK sent,
  // NAK received, replay started, REPLAY_NUM rollover.
  int unsigned dl_cnt[5];

  task run_phase(uvm_phase phase);
    rivet_link_status_vif sv;
    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", sv))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")
    phase.raise_objection(this);
    vseq = rivet_dl_fault_vseq::type_id::create("dl_fault_vseq");
    vseq.fault    = fault;
    vseq.ack_drop = ack_drop;
    vseq.roll_n   = roll_n;
    vseq.burst_n  = burst_n;
    vseq.burst_dw = burst_dw;
    vseq.expect_replay = expect_replay;
    vseq.err_msg_en    = err_msg_en;
    fork
      forever begin
        @(posedge sv.pclk);
        for (int b = 0; b < 5; b++) if (sv.dl_event[b] === 1'b1) dl_cnt[b]++;
      end
    join_none
    vseq.start(env.vsqr);
    phase.drop_objection(this);
  endtask

  // The event the fault must produce, and those a clean link must not.
  function void check_events();
    bit [4:0] need, never;
    string    names[5] = '{"LCRC error", "NAK sent", "NAK received", "replay", "REPLAY_NUM rollover"};
    unique case (fault)
      rivet_dl_fault_vseq::F_LCRC:        begin need = 5'b00011; never = 5'b10100; end
      rivet_dl_fault_vseq::F_SEQ_DUP:     begin need = 5'b00000; never = 5'b11111; end
      rivet_dl_fault_vseq::F_NAK_RX:      begin need = 5'b01100; never = 5'b10011; end
      rivet_dl_fault_vseq::F_ACK_LOST:    begin need = 5'b01000; never = 5'b00111; end
      rivet_dl_fault_vseq::F_REPLAY_ROLL: begin need = 5'b11000; never = 5'b00111; end
    endcase
    // A Nak that acknowledged every TLP: no replay at all.
    if (!expect_replay) begin
      need  = need & ~5'b01000;
      never = never | 5'b01000;
    end
    `uvm_info(get_type_name(), $sformatf("dbg_dl_event_o pulses: lcrc=%0d nak_tx=%0d nak_rx=%0d replay=%0d roll=%0d",
              dl_cnt[0], dl_cnt[1], dl_cnt[2], dl_cnt[3], dl_cnt[4]), UVM_LOW)
    for (int b = 0; b < 5; b++) begin
      if (need[b] && (dl_cnt[b] == 0))
        `uvm_error(get_type_name(), $sformatf("dbg_dl_event_o: no %s pulse for this fault", names[b]))
      if (never[b] && (dl_cnt[b] != 0))
        `uvm_error(get_type_name(), $sformatf("dbg_dl_event_o: %0d %s pulses, expected none", dl_cnt[b], names[b]))
    end
  endfunction

  virtual function void check_fault();
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!vseq.back_in_l0)
      `uvm_error(get_type_name(), "Link is not in L0 at the end of the test")
    check_fault();
    check_events();
  endfunction

  function int unsigned peer_stat(string name);
    return vseq.peer_stat(name);
  endfunction
endclass : rivet_dl_fault_base_test
