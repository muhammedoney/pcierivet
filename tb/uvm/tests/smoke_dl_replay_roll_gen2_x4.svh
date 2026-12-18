// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: REPLAY_NUM rollover retrains the link and the burst still completes.

class smoke_dl_replay_roll_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_replay_roll_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_REPLAY_ROLL;
    ack_drop = 0;
  endfunction

  function void check_fault();
    if (vseq.recovery_entries < 1)
      `uvm_error(get_type_name(), "REPLAY_NUM rollover did not retrain the link")
    if (peer_stat("peer_stat_rx_accepted") != vseq.burst_n)
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d TLPs, expected %0d", peer_stat("peer_stat_rx_accepted"), vseq.burst_n))
  endfunction
endclass : smoke_dl_replay_roll_gen2_x4
