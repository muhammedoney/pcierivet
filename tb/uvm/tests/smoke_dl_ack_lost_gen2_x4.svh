// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: lost ACKs make the DUT replay on its replay timer.

class smoke_dl_ack_lost_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_ack_lost_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_ACK_LOST;
    ack_drop = 0;
  endfunction

  function void check_fault();
    if (peer_stat("peer_stat_ack_dropped") < 1)
      `uvm_error(get_type_name(), "Peer dropped no ACKs")
    if (peer_stat("peer_stat_dut_dup") < 1)
      `uvm_error(get_type_name(), "DUT did not replay on timer expiry")
    if (peer_stat("peer_stat_rpl_timed") < 1)
      `uvm_error(get_type_name(), "No replay timer expiry was timed (3.5.2.1)")
    if (peer_stat("peer_stat_rx_accepted") != vseq.burst_n)
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d TLPs, expected %0d", peer_stat("peer_stat_rx_accepted"), vseq.burst_n))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Unexpected Recovery entries=%0d", vseq.recovery_entries))
  endfunction
endclass : smoke_dl_ack_lost_gen2_x4
