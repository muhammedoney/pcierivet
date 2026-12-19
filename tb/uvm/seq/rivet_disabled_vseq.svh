// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// L0 → Recovery (Disable Link TS) → Disabled → Detect → L0. The link goes
// DL_Down, so Command and BAR0 set before must read back at reset values.

class rivet_disabled_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_disabled_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  int unsigned watchdog_cycles = 200_000;
  int unsigned hold_l0_cycles  = 400;
  // late: the partner sends the bit only once the DUT is in Recovery.Idle,
  // after a plain Recovery (a Downstream Port directed late, 4.2.6.4.5).
  bit          late            = 0;
  // Most PCLKs allowed in Disabled; 0: no limit. With the partner's
  // Electrical Idle exit the DUT must leave before its 2 ms timeout.
  int unsigned max_dis_cyc     = 0;
  int unsigned retrain_watch   = 200_000;

  rivet_link_status_vif status_vif;

  function new(string name = "rivet_disabled_vseq");
    super.new(name);
  endfunction

  task cfg_access(bit wr, bit [9:0] a, bit [31:0] d, output bit [31:0] rd);
    rivet_cfg_mgmt_one_seq s;
    s = rivet_cfg_mgmt_one_seq::type_id::create("cfg_one");
    s.wr = wr; s.a = a; s.d = d;
    s.start(p_sequencer.cfg_sqr);
    rd = s.rd;
  endtask

  // A plain Recovery; once the DUT reaches Recovery.Idle (0x0e), TS1s with
  // the bit at once.
  task automatic send_late();
    int unsigned c;
    uvm_config_db#(bit)::set(null, "*", "peer_recovery_plain", 1'b1);
    uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b1);
    for (c = 0; (c < 20_000) && (status_vif.cfg_ltssm_state != 6'h0E); c++)
      @(posedge status_vif.pclk);
    if (status_vif.cfg_ltssm_state != 6'h0E)
      `uvm_fatal(get_type_name(), "DUT did not reach Recovery.Idle before the late bit")
    uvm_config_db#(bit)::set(null, "*", "peer_tc_now", 1'b1);
  endtask

  task body();
    int unsigned cyc;
    int unsigned dis_cyc;
    logic [5:0]  prev;
    bit          reached;
    bit          saw_dis;
    bit          back_l0;
    bit          fired;
    bit [31:0]   rd;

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

    cfg_access(1'b1, 10'h001, 32'h0000_0006, rd);
    cfg_access(1'b1, 10'h004, 32'h1000_0000, rd);
    cfg_access(1'b0, 10'h001, 32'h0, rd);
    if (rd[2:1] !== 2'b11)
      `uvm_fatal(get_type_name(), $sformatf("Command 0x%04h before Disable, MSE/BME not set", rd[15:0]))

    uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
    if (late) send_late();
    else uvm_config_db#(bit)::set(null, "*", "peer_disable_go", 1'b1);

    saw_dis = 1'b0;
    dis_cyc = 0;
    back_l0 = 1'b0;
    for (cyc = 0; cyc < retrain_watch; cyc++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state !== prev) begin
        `uvm_info(get_type_name(),
                  $sformatf("LTSSM 0x%02h -> 0x%02h @%0d",
                            prev, status_vif.cfg_ltssm_state, cyc), UVM_LOW)
        prev = status_vif.cfg_ltssm_state;
      end
      if (status_vif.cfg_ltssm_state == 6'h20) begin
        saw_dis = 1'b1;
        dis_cyc++;
      end
      if (saw_dis && (status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        back_l0 = 1'b1; break;
      end
    end

    void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_fired", fired));
    if (!fired)
      `uvm_fatal(get_type_name(), "Peer did not pulse Disable inject")
    if (!saw_dis)
      `uvm_fatal(get_type_name(), "Did not enter Disabled (0x20)")
    if (!back_l0)
      `uvm_fatal(get_type_name(), "Did not return to L0 after Disabled")
    if ((max_dis_cyc != 0) && (dis_cyc > max_dis_cyc))
      `uvm_error(get_type_name(), $sformatf("DUT stayed %0d PCLKs in Disabled after the partner left Electrical Idle, limit %0d", dis_cyc, max_dis_cyc))

    // DL_Down on an upstream port is a Conventional Reset of the function.
    cfg_access(1'b0, 10'h001, 32'h0, rd);
    if (rd[15:0] !== 16'h0000)
      `uvm_error(get_type_name(), $sformatf("Command 0x%04h after Disable, expected 0x0000", rd[15:0]))
    cfg_access(1'b0, 10'h004, 32'h0, rd);
    if (rd !== 32'h0)
      `uvm_error(get_type_name(), $sformatf("BAR0 0x%08h after Disable, expected 0", rd))

    `uvm_info(get_type_name(), "Disabled → Detect → L0 OK", UVM_LOW)
  endtask
endclass : rivet_disabled_vseq
