// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: the peer answers a TLP with a Nak naming that same TLP. The Nak
// acknowledges it (3.5.2.1), so the DUT purges it and replays nothing.

class smoke_dl_nak_own_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_nak_own_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_NAK_RX;
    ack_drop = 0;
    uvm_config_db#(bit)::set(null, "*", "peer_nak_own", 1'b1);
    expect_replay = 0;
  endfunction

  function void check_fault();
    if (peer_stat("peer_stat_nak_tx") != 1)
      `uvm_error(get_type_name(), "Peer did not send exactly one NAK")
    if (peer_stat("peer_stat_dut_dup") != 0)
      `uvm_error(get_type_name(), $sformatf("DUT sent %0d TLP(s) again after a Nak that acknowledged them", peer_stat("peer_stat_dut_dup")))
    if (peer_stat("peer_stat_rx_accepted") != 1)
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d TLPs, expected 1", peer_stat("peer_stat_rx_accepted")))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Unexpected Recovery entries=%0d", vseq.recovery_entries))
  endfunction
endclass : smoke_dl_nak_own_gen2_x4
