// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// L0 → Recovery (Hot Reset TS) → Hot_Reset → Detect → L0. Command and BAR0
// set before the Hot Reset must read back at their reset values after it.

// One cfg_mgmt access: a write when wr is set, else a read into rd.
class rivet_cfg_mgmt_one_seq extends rivet_cfg_mgmt_rw_seq;
  `uvm_object_utils(rivet_cfg_mgmt_one_seq)
  bit        wr;
  bit [9:0]  a;
  bit [31:0] d;
  bit [31:0] rd;
  function new(string name = "rivet_cfg_mgmt_one_seq");
    super.new(name);
  endfunction
  task body();
    if (wr) do_write(a, d, 4'hF); else do_read(a, rd);
  endtask
endclass : rivet_cfg_mgmt_one_seq

class rivet_hot_reset_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_hot_reset_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  int unsigned watchdog_cycles = 200_000;
  int unsigned hold_l0_cycles  = 400;
  // late: the partner sends the bit only once the DUT is in Recovery.Idle,
  // after a plain Recovery (a Downstream Port directed late, 4.2.6.4.5).
  bit          late            = 0;
  int unsigned retrain_watch   = 200_000;

  rivet_link_status_vif status_vif;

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


  function new(string name = "rivet_hot_reset_vseq");
    super.new(name);
  endfunction

  task cfg_access(bit wr, bit [9:0] a, bit [31:0] d, output bit [31:0] rd);
    rivet_cfg_mgmt_one_seq s;
    s = rivet_cfg_mgmt_one_seq::type_id::create("cfg_one");
    s.wr = wr; s.a = a; s.d = d;
    s.start(p_sequencer.cfg_sqr);
    rd = s.rd;
  endtask

  task body();
    int unsigned cyc;
    logic [5:0]  prev;
    bit          reached;
    bit          saw_hot;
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

    // Enumerate as a host would: Memory Space and Bus Master Enable, a BAR0
    // base. A Hot Reset must return both to their reset values.
    cfg_access(1'b1, 10'h001, 32'h0000_0006, rd);
    cfg_access(1'b1, 10'h004, 32'h1000_0000, rd);
    cfg_access(1'b0, 10'h001, 32'h0, rd);
    if (rd[2:1] !== 2'b11)
      `uvm_fatal(get_type_name(), $sformatf("Command 0x%04h before Hot Reset, MSE/BME not set", rd[15:0]))
    cfg_access(1'b0, 10'h004, 32'h0, rd);
    if (rd == 32'h0)
      `uvm_fatal(get_type_name(), "BAR0 still 0 before Hot Reset")

    uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
    if (late) send_late();
    else uvm_config_db#(bit)::set(null, "*", "peer_hot_reset_go", 1'b1);

    saw_hot = 1'b0;
    back_l0 = 1'b0;
    for (cyc = 0; cyc < retrain_watch; cyc++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state !== prev) begin
        `uvm_info(get_type_name(),
                  $sformatf("LTSSM 0x%02h -> 0x%02h @%0d",
                            prev, status_vif.cfg_ltssm_state, cyc), UVM_LOW)
        prev = status_vif.cfg_ltssm_state;
      end
      if (status_vif.cfg_ltssm_state == 6'h27)
        saw_hot = 1'b1;
      if (saw_hot && (status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        back_l0 = 1'b1; break;
      end
    end

    void'(uvm_config_db#(bit)::get(null, "*", "peer_recovery_fired", fired));
    if (!fired)
      `uvm_fatal(get_type_name(), "Peer did not pulse Hot Reset inject")
    if (!saw_hot)
      `uvm_fatal(get_type_name(), "Did not enter Hot_Reset (0x27)")
    if (!back_l0)
      `uvm_fatal(get_type_name(), "Did not return to L0 after Hot Reset")

    // Hot Reset is a Conventional Reset: configuration space is back at its
    // reset values (there are no sticky registers in it).
    cfg_access(1'b0, 10'h001, 32'h0, rd);
    if (rd[15:0] !== 16'h0000)
      `uvm_error(get_type_name(), $sformatf("Command 0x%04h after Hot Reset, expected 0x0000", rd[15:0]))
    cfg_access(1'b0, 10'h004, 32'h0, rd);
    if (rd !== 32'h0)
      `uvm_error(get_type_name(), $sformatf("BAR0 0x%08h after Hot Reset, expected 0", rd))

    `uvm_info(get_type_name(), "Hot Reset → Detect → L0 OK", UVM_LOW)
  endtask
endclass : rivet_hot_reset_vseq

// Downstream port already in L0. It originates Hot Reset or Link Disable.
class rivet_dn_reset_vseq extends uvm_sequence;
  `uvm_object_utils(rivet_dn_reset_vseq)
  `uvm_declare_p_sequencer(rivet_virtual_sequencer)

  bit          link_disable = 0;
  int unsigned retrain_watch = 400_000;

  rivet_link_status_vif status_vif;

  function new(string name = "rivet_dn_reset_vseq");
    super.new(name);
  endfunction

  task body();
    int unsigned cyc;
    logic [5:0]  prev;
    logic [5:0]  want;
    bit          saw;
    bit          back_l0;

    if (!uvm_config_db#(rivet_link_status_vif)::get(null, "uvm_test_top", "status_vif", status_vif))
      `uvm_fatal(get_type_name(), "rivet_link_status_if not set")

    want = link_disable ? 6'h20 : 6'h27;
    prev = status_vif.cfg_ltssm_state;
    uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
    uvm_config_db#(bit)::set(null, "*", "peer_dir_ts", 1'b1);
    if (link_disable)
      status_vif.link_disable_req = 1'b1;
    else
      status_vif.hot_reset_req = 1'b1;
    uvm_config_db#(bit)::set(null, "*", "peer_recovery_go", 1'b1);

    saw = 1'b0;
    back_l0 = 1'b0;
    for (cyc = 0; cyc < retrain_watch; cyc++) begin
      @(posedge status_vif.pclk);
      if (status_vif.cfg_ltssm_state !== prev) begin
        `uvm_info(get_type_name(),
                  $sformatf("LTSSM 0x%02h -> 0x%02h @%0d",
                            prev, status_vif.cfg_ltssm_state, cyc), UVM_LOW)
        prev = status_vif.cfg_ltssm_state;
      end
      if (status_vif.cfg_ltssm_state == want)
        saw = 1'b1;
      if (saw) begin
        status_vif.hot_reset_req = 1'b0;
        status_vif.link_disable_req = 1'b0;
      end
      if (saw && (status_vif.cfg_ltssm_state == 6'h10) && status_vif.link_up) begin
        back_l0 = 1'b1;
        break;
      end
    end
    status_vif.hot_reset_req = 1'b0;
    status_vif.link_disable_req = 1'b0;
    if (!saw)
      `uvm_fatal(get_type_name(),
        $sformatf("Did not enter 0x%02h", want))
    if (!back_l0)
      `uvm_fatal(get_type_name(), "Did not return to L0")
    `uvm_info(get_type_name(),
      link_disable ? "Link Disable → Detect → L0 OK"
                   : "Downstream Hot Reset → Detect → L0 OK", UVM_LOW)
  endtask
endclass : rivet_dn_reset_vseq
