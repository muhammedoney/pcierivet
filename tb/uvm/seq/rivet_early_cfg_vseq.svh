// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Configuration reads at the earliest legal moment. The CfgRd of DW0 is
// queued in the partner while the link is still down, so it goes out in the
// first slot after flow control initialization: once after power-on, and once
// after a Hot Reset, when configuration space is being reset as well.

class rivet_early_cfg_vseq extends rivet_cfg_walk_seq;
  `uvm_object_utils(rivet_early_cfg_vseq)

  // Results: DW0 from each read, and pclk cycles from link up to completion.
  bit [31:0]   id_first, id_after_reset;
  int unsigned cyc_first, cyc_after_reset;

  function new(string name = "rivet_early_cfg_vseq");
    super.new(name);
    cpl_wait_cycles = 400_000;   // covers link training
    own_id_exp      = 16'h0000;  // no Type 0 CfgWr yet (2.2.6.2)
  endfunction

  task early_read(output bit [31:0] id, output int unsigned cyc);
    int unsigned n;
    n = 0;
    if (status_vif.link_up)
      `uvm_error(get_type_name(), "The link was already up when the read was queued")
    fork
      forever begin
        @(posedge status_vif.pclk);
        if (status_vif.link_up) n++;
      end
      rd32(10'd0, id);
    join_any
    disable fork;
    cyc = n;
  endtask

  task walk();
    bit seen;
    early_read(id_first, cyc_first);

    // Give the function an ID, which the Hot Reset must clear.
    own_id_exp = cfg_bdf;
    wr32(10'd15, 4'h1, 32'h0000_000B);

    uvm_config_db#(bit)::set(null, "*", "peer_recovery_fired", 1'b0);
    uvm_config_db#(bit)::set(null, "*", "peer_hot_reset_go", 1'b1);
    seen = 1'b0;
    for (int unsigned c = 0; (c < 20_000) && !seen; c++) begin
      @(posedge status_vif.pclk);
      seen = (status_vif.cfg_ltssm_state == 6'h27) && !status_vif.link_up;
    end
    if (!seen) `uvm_fatal(get_type_name(), "Did not enter Hot Reset (0x27)")
    own_id_exp = 16'h0000;
    early_read(id_after_reset, cyc_after_reset);
    walk_done = 1'b1;
  endtask

  // The walk itself trains the link: no bring_up() first.
  task bring_up();
    wait (status_vif.preset_n === 1'b1);
  endtask
endclass : rivet_early_cfg_vseq
