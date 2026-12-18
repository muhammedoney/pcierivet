// Copyright 2026 Rivet contributors
// SPDX-License-Identifier: Apache-2.0
// Gen2 x4: the peer NAKs a DUT MemWr and the DUT replays it.

class smoke_dl_nak_rx_gen2_x4 extends rivet_dl_fault_base_test;
  `uvm_component_utils(smoke_dl_nak_rx_gen2_x4)

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void configure();
    fault    = rivet_dl_fault_vseq::F_NAK_RX;
    ack_drop = 0;
  endfunction

  function void check_fault();
    if (peer_stat("peer_stat_nak_tx") != 1)
      `uvm_error(get_type_name(), "Peer did not send exactly one NAK")
    if (peer_stat("peer_stat_dut_dup") < 1)
      `uvm_error(get_type_name(), "DUT did not replay after the NAK")
    if (peer_stat("peer_stat_rx_accepted") != 1)
      `uvm_error(get_type_name(), $sformatf("Peer accepted %0d TLPs, expected 1", peer_stat("peer_stat_rx_accepted")))
    if (env.scoreboard.pkt_n["rq"] != 1)
      `uvm_error(get_type_name(), $sformatf("RQ accepted %0d packets, expected 1", env.scoreboard.pkt_n["rq"]))
    if (vseq.recovery_entries != 0)
      `uvm_error(get_type_name(), $sformatf("Unexpected Recovery entries=%0d", vseq.recovery_entries))
  endfunction
endclass : smoke_dl_nak_rx_gen2_x4
