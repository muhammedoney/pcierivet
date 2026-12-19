// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// L0 → RxValid drop, RxStatus error or TS1 from the peer → Recovery.RcvrLock/Cfg/Idle → L0.

class rivet_recovery_l0_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_recovery_l0_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  int unsigned watchdog_cycles = 200_000;
  int unsigned hold_l0_cycles  = 400;
  int unsigned recovery_watch  = 120_000;
  // 0: trigger via RxValid drop (peer_recovery_go); 1: peer RxStatus error
  // inject with RxValid held high (peer_rxstatus_err_go).
  bit          rxstatus_err    = 0;
  // 1: the peer sends TS1s with RxValid held high (peer_rec_ts_go), as a
  // host starts a retrain or a speed change.
  bit          ts_entry        = 0;
  // 1: set Extended Synch in Link Control first. The DUT must send at least
  // ext_synch_ts1 TS1s in Recovery.RcvrLock before its first TS2 (4.2.6.4.1):
  // 1024 in the spec, the bench's N_TS1_POLLING here, as its timers are scaled.
  bit          ext_synch       = 0;
  int unsigned ext_synch_ts1   = 32;

  rivet_link_status_vif status_vif;

  function new(string name = "rivet_recovery_l0_vseq");
    super.new(name);
  endfunction

  task body();
    int unsigned cyc;
    logic [5:0]  prev;
    bit          reached;
    bit          saw_rlock;
    bit          back_l0;
    bit          fired;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")

    wait (status_vif.preset_n === 1'b1);
    prev = 6'h3F; reached = 1'b0;
    for (cyc = 0; cyc < watchdog_cycles; cyc++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state !== prev) begin
        `uvm_info(get_type_name(),
                  $sformatf("LTSSM 0x%02h -> 0x%02h @%0d",
                            prev, status_vif.cfg_ltssm_state, cyc), UVM_LOW)
        prev = status_vif.cfg_ltssm_state;
      end
      if ((status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        reached = 1'b1; break;
      end
    end
    if (!reached)
      `uvm_fatal(get_type_name(), "Did not reach L0")

    repeat (hold_l0_cycles) @(posedge status_vif.pclk);
    if (ext_synch) begin
      rivet_cfg_mgmt_one_seq lc;
      lc = rivet_cfg_mgmt_one_seq::type_id::create("link_ctl");
      lc.wr = 1'b1;
      lc.a  = 10'd32;
      lc.d  = 32'h0000_0080;
      lc.start(p_sequencer.cfg_sqr);
      uvm_config_db#(int unsigned)::set(null, "*", "peer_dut_ts1_run", 0);
    end

    if (ts_entry) begin
      uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
      uvm_config_db#(bit)::set(null, "*", "peer_rec_ts_go", 1'b1);
    end else if (rxstatus_err) begin
      uvm_config_db#(bit)::set(null, "*", "peer_rxstatus_err_fired", 1'b0);
      uvm_config_db#(bit)::set(null, "*", "peer_rxstatus_err_go", 1'b1);
    end else begin
      uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
      uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b1);
    end

    saw_rlock = 1'b0;
    back_l0   = 1'b0;
    for (cyc = 0; cyc < recovery_watch; cyc++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state !== prev) begin
        `uvm_info(get_type_name(),
                  $sformatf("LTSSM 0x%02h -> 0x%02h @%0d",
                            prev, status_vif.cfg_ltssm_state, cyc), UVM_LOW)
        prev = status_vif.cfg_ltssm_state;
      end
      if (status_vif.cfg_ltssm_state == 6'h0B)
        saw_rlock = 1'b1;
      if (saw_rlock && (status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        back_l0 = 1'b1; break;
      end
      if (status_vif.cfg_ltssm_state == 6'h00 && saw_rlock)
        `uvm_fatal(get_type_name(), "Recovery timed out to Detect.Quiet")
    end

    if (rxstatus_err)
      void'(uvm_config_db#(bit)::get(null, "*", "peer_rxstatus_err_fired", fired));
    else
      void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_fired", fired));
    if (!fired)
      `uvm_fatal(get_type_name(), rxstatus_err ? "Peer did not inject RxStatus error"
                                               : ts_entry ? "Peer did not start sending TS1"
                                               : "Peer did not pulse RxValid drop")
    if (!saw_rlock)
      `uvm_fatal(get_type_name(), "Did not enter Recovery.RcvrLock")
    if (!back_l0)
      `uvm_fatal(get_type_name(), "Did not return to L0 after Recovery")

    if (ext_synch) begin
      int unsigned run;
      run = 0;
      void'(uvm_config_db#(int unsigned)::get(null, "*", "peer_dut_ts1_run", run));
      `uvm_info(get_type_name(), $sformatf("DUT TS1s before its first TS2 in Recovery: %0d", run), UVM_LOW)
      if (run < ext_synch_ts1)
        `uvm_error(get_type_name(), $sformatf("Extended Synch set: the DUT sent %0d TS1s before its first TS2, at least %0d (4.2.6.4.1)", run, ext_synch_ts1))
    end
    `uvm_info(get_type_name(), "Recovery L0 round-trip OK", UVM_LOW)
  endtask
endclass : rivet_recovery_l0_vseq
