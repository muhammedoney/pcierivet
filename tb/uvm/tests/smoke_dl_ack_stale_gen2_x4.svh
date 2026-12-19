// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: the peer answers every TLP with its last Ack again, which
// acknowledges nothing new. Such an Ack neither resets REPLAY_NUM nor
// restarts the replay timer (3.5.2.1): REPLAY_NUM still rolls over, the link
// retrains, and the burst completes.

class smoke_dl_ack_stale_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_ack_stale_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_REPLAY_ROLL;
    ack_drop = 0;
    uvm_config_db#(bit)::set(null, "*", "peer_ack_stale", 1'b1);
  endfunction

  function void check_fault();
    if (vseq.recovery_entries < 1)
      `uvm_error(get_type_name(), "Repeated Acks kept REPLAY_NUM from rolling over: no retrain")
    if (peer_stat("peer_stat_rx_accepted") != vseq.burst_n)
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d TLPs, expected %0d", peer_stat("peer_stat_rx_accepted"), vseq.burst_n))
  endfunction
endclass : smoke_dl_ack_stale_gen2_x4
